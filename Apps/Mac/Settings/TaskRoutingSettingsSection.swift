import SwiftUI
import EnsembleKit

/// Settings > Models > Task routing: which model does each side job, whatever model the session runs on. One row per
/// task (`RoutedTask.offered`) with what it changes, its default and a chip that opens the model picker; the daily
/// picture limit under the image row; and the Auto safety check's model, which is the same saved setting as in General.
/// For a settings `Form`.
struct TaskRoutingSettingsSection: View {
    let store: SessionStore
    let billing: [String: ModelBilling]?
    /// Snapshots draw the models already in the store instead of asking the engine.
    var loadsModels = true
    @AppStorage private var safetyModel: String
    @Environment(\.theme) private var theme

    init(store: SessionStore, billing: [String: ModelBilling]?, defaults: UserDefaults = .standard, loadsModels: Bool = true) {
        self.store = store
        self.billing = billing
        self.loadsModels = loadsModels
        // The safety check's own key: this row and General > Safety check for Auto are one setting.
        _safetyModel = AppStorage(wrappedValue: "", SafetyCheckSettings.Key.model, store: defaults)
    }

    var body: some View {
        let routing = store.taskRouting
        Section {
            ForEach(RoutedTask.offered) { task in
                TaskRouteRow(task: task, store: store, billing: billing)
                if task == .imageGeneration {
                    PicturesPerDayRow(store: store)
                }
            }
            safetyCheckRow
            if let problem = routing.saveError {
                Text(problem)
                    .font(theme.font(size: 12))
                    .foregroundStyle(theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("Task routing")
        } footer: {
            Text("Each task runs on its row's model, whatever model the session uses. What the task needs (the prompt, the reply, the diff or the pictures) goes to that model's provider, which can be another provider than the session's.")
                .font(theme.font(size: 11.5))
                .foregroundStyle(theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .task {
            guard loadsModels else { return }
            await store.refreshImageModels()
            await store.loadSafetyCheckModels()
        }
        .onChange(of: safetyModel) { applySafetyModel() }
    }

    // MARK: Safety check

    private var safetyCheckRow: some View {
        let check = store.safetyCheck
        let models = check.models.map {
            ModelInfo(ref: $0.ref, name: $0.name, providerName: $0.providerName ?? $0.ref.providerID)
        }
        let saved = ModelRef(string: safetyModel)
        let missing = saved.flatMap { ref in check.models.contains { $0.ref.isSameModel(as: ref) } || check.models.isEmpty ? nil : ref }
        return TaskRowLayout(
            title: "Auto safety check",
            detail: "A model reads the commands OpenCode agents in Auto want to run and approves the routine ones. Its other settings are in General, Safety check for Auto.",
            defaultLabel: "Same provider as each session",
            showsDefault: saved != nil,
            note: check.isOn ? nil : "The safety check is off. Turn it on in General to use this model.",
            problem: missing.map { "\(store.modelName($0)) is not available. Until it is back or another is chosen, each session's own provider is used." }
        ) {
            SettingsModelChip(
                title: "Auto safety check",
                models: models,
                billing: billing,
                current: missing == nil ? saved : nil,
                currentName: saved.map { ref in check.models.first { $0.ref.isSameModel(as: ref) }?.name ?? store.modelName(ref) },
                missing: missing != nil,
                defaultLabel: "Same provider as each session",
                emptyNote: "No model the check can use is listed yet."
            ) { ref in
                safetyModel = ref?.description ?? ""
            }
            .disabled(!check.isOn)
        }
    }

    /// Copies the saved model into the store, as General's section does.
    private func applySafetyModel() {
        var settings = store.safetyCheck.settings
        settings.model = ModelRef(string: safetyModel)
        store.safetyCheck.settings = settings
    }
}

// MARK: - One task

/// A task's row: its name, what choosing a model changes, the default, and the chip.
private struct TaskRouteRow: View {
    let task: RoutedTask
    let store: SessionStore
    let billing: [String: ModelBilling]?

    var body: some View {
        let routing = store.taskRouting
        let resolved = store.route(for: task)
        let models = offeredModels
        TaskRowLayout(
            title: task.title,
            detail: task.detail,
            defaultLabel: task.defaultLabel,
            showsDefault: resolved.model != nil || resolved.unavailable != nil,
            note: note(models: models),
            problem: resolved.unavailable.map(problem(with:))
        ) {
            SettingsModelChip(
                title: task.title,
                models: models ?? [],
                billing: task == .imageGeneration ? imageBilling : billing,
                current: resolved.model,
                currentName: (resolved.model ?? resolved.unavailable).map { name(of: $0) },
                missing: resolved.unavailable != nil,
                defaultLabel: task.defaultLabel,
                emptyNote: emptyNote
            ) { ref in
                routing.setRoute(ref.map(TaskRoute.model) ?? .taskDefault, for: task)
            }
        }
    }

    /// The models the chip's picker lists: image models for the image row, else the chat models the task can run on.
    /// Nil while the image models are not known yet.
    private var offeredModels: [ModelInfo]? {
        switch task.modelKind {
        case .image:
            return store.taskRouting.imageModels.map { list in
                list.map { image in
                    ModelInfo(ref: image.ref, name: image.name, providerName: image.providerName, available: image.available,
                              inputKinds: image.acceptsImages ? ["text", "image"] : ["text"], outputKinds: ["image"])
                }
            }
        case .chat, .chatReadingPictures:
            let refs = store.taskRouting.offered(for: task, chatModels: store.models) ?? []
            // Models that cannot run now stay in the list, greyed out by the picker, so the user sees what a key adds.
            return store.models.filter { model in
                refs.contains { $0.isSameModel(as: model.ref) } || (!model.available && fitsWhenSetUp(model))
            }
        }
    }

    private func fitsWhenSetUp(_ model: ModelInfo) -> Bool {
        var ready = model
        ready.available = true
        return store.taskRouting.offered(for: task, chatModels: [ready])?.isEmpty == false
    }

    private var imageBilling: [String: ModelBilling] {
        Dictionary((store.taskRouting.imageModels ?? []).map { (ModelBilling.key(for: $0.ref), $0.billing) }, uniquingKeysWith: { a, _ in a })
    }

    private func name(of ref: ModelRef) -> String {
        if task == .imageGeneration, let image = store.taskRouting.imageModels?.first(where: { $0.ref.isSameModel(as: ref) }) {
            return image.name
        }
        return store.modelName(ref)
    }

    /// Why the saved model is not used, and what happens instead. A model that is listed and can run but cannot do the
    /// task (no tool calls, no pictures) says so instead of "not available".
    private func problem(with saved: ModelRef) -> String {
        let name = name(of: saved)
        if task.modelKind != .image, let listed = store.models.first(where: { $0.ref.isSameModel(as: saved) }), listed.available {
            let reason = task.modelKind == .chatReadingPictures && listed.inputKinds?.contains("image") != true
                ? "\(name) cannot read pictures" : "\(name) cannot call tools, which this task needs"
            return "\(reason). Until another is chosen, \(fallbackWords)."
        }
        return "\(name) is not available. Until it is back or another is chosen, \(fallbackWords)."
    }

    /// What the task does while its saved model is missing.
    private var fallbackWords: String {
        switch task {
        case .imageGeneration: "the image tool tells the agent no model is set"
        case .secondOpinion: "Second opinion asks which model each time"
        case .sessionTitles: "titles stay the first line of the message"
        case .commitAndPullRequestText: "the session's own model writes them"
        case .describePictures: "pictures are sent as they are"
        case .reviewEachTurn: "turns are not reviewed"
        }
    }

    private var emptyNote: String {
        switch task.modelKind {
        case .image: "No model that makes pictures is set up."
        case .chatReadingPictures: "No model that reads pictures is set up."
        case .chat: "No model is set up."
        }
    }

    /// The image row says how to get image models when there are none, and Gemini's in particular.
    private func note(models: [ModelInfo]?) -> String? {
        guard task == .imageGeneration, let models else { return nil }
        let usable = models.filter(\.available)
        if usable.isEmpty {
            return "No model that makes pictures is set up. Image models appear here once a provider that has them is added under Accounts. For Gemini's image models, add a Google AI Studio key."
        }
        if !usable.contains(where: { $0.ref.providerID.hasPrefix("google") }) {
            return "For Gemini's image models, add a Google AI Studio key under Accounts."
        }
        return nil
    }
}

/// The two columns of a routing row: name, what it changes, the default and any problem on the left; the control on
/// the right.
private struct TaskRowLayout<Control: View>: View {
    let title: String
    let detail: String
    let defaultLabel: String
    /// While a model is chosen the row names its default, which the reset button goes back to. At the default the
    /// chip itself shows it.
    let showsDefault: Bool
    let note: String?
    /// Why a saved model is not used, and what happens instead.
    let problem: String?
    @ViewBuilder let control: Control
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .top, spacing: theme.z(16)) {
            VStack(alignment: .leading, spacing: theme.z(3)) {
                Text(title)
                    .foregroundStyle(theme.textPrimary)
                Text(detail)
                    .font(theme.font(size: 11.5))
                    .foregroundStyle(theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                if showsDefault {
                    Text("Default: \(defaultLabel)")
                        .font(theme.font(size: 11.5))
                        .foregroundStyle(theme.textTertiary)
                }
                if let problem {
                    Label {
                        Text(problem)
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle")
                    }
                    .font(theme.font(size: 11.5))
                    .foregroundStyle(theme.warning)
                    .padding(.top, theme.z(2))
                }
                if let note {
                    Text(note)
                        .font(theme.font(size: 11.5))
                        .foregroundStyle(theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, theme.z(2))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            control
        }
        .padding(.vertical, theme.z(3))
        .accessibilityElement(children: .contain)
    }
}

// MARK: - The chip

/// A settings chip that opens the composer's model picker in a popover, with the task's default as the last row. Nil
/// means the default. A saved model that is gone shows its name with "not available" and keeps the picker's check off.
struct SettingsModelChip: View {
    let title: String
    let models: [ModelInfo]
    let billing: [String: ModelBilling]?
    let current: ModelRef?
    let currentName: String?
    let missing: Bool
    let defaultLabel: String
    let emptyNote: String
    let onPick: (ModelRef?) -> Void
    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @State private var open = false
    @State private var hovering = false

    private var shown: String { currentName ?? defaultLabel }

    private var isSet: Bool { current != nil || missing }

    var body: some View {
        HStack(spacing: theme.z(4)) {
            if isSet {
                IconButton("arrow.uturn.backward", help: "Back to the default: \(defaultLabel)", size: 26) {
                    onPick(nil)
                }
            }
            Button { open.toggle() } label: {
                HStack(spacing: theme.z(6)) {
                    if missing {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(theme.font(size: 10.5))
                            .foregroundStyle(theme.warning)
                    }
                    Text(shown)
                        .font(theme.font(size: 12.5))
                        .foregroundStyle(isSet && !missing ? theme.textPrimary : theme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(theme.font(size: 8.5, weight: .semibold))
                        .foregroundStyle(theme.textTertiary)
                }
                .padding(.horizontal, theme.z(10))
                .frame(height: theme.z(28))
                .frame(maxWidth: theme.z(240))
                .background(
                    RoundedRectangle(cornerRadius: theme.z(7), style: .continuous)
                        .fill(hovering || open ? theme.hover : (theme.isDark ? Color.white.opacity(0.04) : Color.black.opacity(0.035)))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: theme.z(7), style: .continuous)
                        .strokeBorder(missing ? theme.warning.opacity(0.6) : theme.border, lineWidth: 1)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: false)
            .onHover { hovering = $0 }
            .help("Choose the model for \(title.lowercased())")
            .accessibilityLabel(title)
            .accessibilityValue(missing ? "\(shown), not available" : shown)
            .popover(isPresented: $open, arrowEdge: .bottom) {
                picker.ensembleTheme()
            }
        }
        .opacity(isEnabled ? 1 : 0.45)
    }

    private var picker: some View {
        VStack(spacing: 0) {
            if models.isEmpty {
                Text(emptyNote)
                    .font(theme.font(size: 12.5))
                    .foregroundStyle(theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(theme.z(12))
                    .frame(width: theme.z(320), alignment: .leading)
            } else {
                ModelPickerView(models: models, billing: billing, current: current, context: nil) { ref in
                    open = false
                    onPick(ref)
                }
            }
            HLine(color: theme.border)
            Button {
                open = false
                onPick(nil)
            } label: {
                HStack(spacing: theme.z(10)) {
                    VStack(alignment: .leading, spacing: theme.z(2)) {
                        Text(defaultLabel)
                            .font(theme.font(size: 13, weight: .medium))
                            .foregroundStyle(theme.textPrimary)
                        Text("The default")
                            .font(theme.font(size: 11.5))
                            .foregroundStyle(theme.textTertiary)
                    }
                    Spacer(minLength: theme.z(8))
                    if !isSet {
                        Image(systemName: "checkmark")
                            .font(theme.font(size: 11, weight: .semibold))
                            .foregroundStyle(theme.accent)
                    }
                }
                .padding(.horizontal, theme.z(10))
                .padding(.vertical, theme.z(6))
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(RowButtonStyle(selected: false, cornerRadius: theme.z(7), raised: true))
            .padding(theme.z(6))
        }
        .frame(width: theme.z(320))
        .background(theme.popover)
    }
}

// MARK: - Daily picture limit

/// How many pictures `generate_image` may make in a day, with today's count. Steps through round numbers.
private struct PicturesPerDayRow: View {
    let store: SessionStore
    @Environment(\.theme) private var theme

    static let steps = [1, 2, 3, 5, 10, 15, 20, 25, 30, 40, 50, 60, 80, 100, 150, 200, 300, 400, 500]

    var body: some View {
        let routing = store.taskRouting
        let limit = routing.imagesPerDay
        let today = store.generatedImages.sentCount(onDayOf: Date())
        HStack(alignment: .center, spacing: theme.z(16)) {
            VStack(alignment: .leading, spacing: theme.z(3)) {
                Text("Pictures a day")
                    .foregroundStyle(theme.textPrimary)
                Text("Across all sessions, counted when a request is sent, and at most \(ImageGenerationLimiter.perTurn) in one turn. \(today) sent today.")
                    .font(theme.font(size: 11.5))
                    .foregroundStyle(theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 0) {
                IconButton("minus", help: "Fewer pictures a day", size: 26) {
                    routing.setImagesPerDay(Self.step(from: limit, up: false))
                }
                .disabled(limit <= TaskRoutingStore.imagesPerDayRange.lowerBound)
                Text("\(limit)")
                    .font(theme.font(size: 12.5).monospacedDigit())
                    .foregroundStyle(theme.textPrimary)
                    .frame(minWidth: theme.z(36))
                    .accessibilityLabel("\(limit) pictures a day")
                IconButton("plus", help: "More pictures a day", size: 26) {
                    routing.setImagesPerDay(Self.step(from: limit, up: true))
                }
                .disabled(limit >= TaskRoutingStore.imagesPerDayRange.upperBound)
            }
            .padding(.horizontal, theme.z(2))
            .background(
                RoundedRectangle(cornerRadius: theme.z(7), style: .continuous)
                    .fill(theme.isDark ? Color.white.opacity(0.04) : Color.black.opacity(0.035))
            )
            .overlay(RoundedRectangle(cornerRadius: theme.z(7), style: .continuous).strokeBorder(theme.border, lineWidth: 1))
        }
        .padding(.vertical, theme.z(3))
    }

    /// The next round number above or below `count`.
    static func step(from count: Int, up: Bool) -> Int {
        if up { return steps.first { $0 > count } ?? count }
        return steps.last { $0 < count } ?? count
    }
}
