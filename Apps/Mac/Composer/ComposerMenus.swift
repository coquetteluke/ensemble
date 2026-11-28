import SwiftUI
import EnsembleKit

/// Permission mode menu: Ask permissions, Accept edits, Plan mode, Auto mode, Bypass permissions (in red). Plan is
/// greyed out, with the reason, where the session's engine has no plan mode.
struct ModeMenuContent: View {
    let current: PermissionMode
    /// Whether the session can use Plan mode; nil while unknown (Plan is offered and checked when chosen).
    var planSupport: PlanModeSupport? = nil
    let onSelect: (PermissionMode) -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.z(2)) {
            ForEach(PermissionMode.allCases, id: \.self) { mode in
                let unavailable = mode == .plan ? planSupport?.reason : nil
                Button {
                    onSelect(mode)
                } label: {
                    HStack(alignment: .top, spacing: theme.z(10)) {
                        Image(systemName: mode.symbolName)
                            .font(theme.font(size: 12.5))
                            .foregroundStyle(mode.isDangerous ? theme.danger : theme.textSecondary)
                            .frame(width: theme.z(18), height: theme.z(18))
                        VStack(alignment: .leading, spacing: theme.z(2)) {
                            Text(mode.label)
                                .font(theme.font(size: 13, weight: .medium))
                                .foregroundStyle(mode.isDangerous ? theme.danger : theme.textPrimary)
                            Text(unavailable ?? mode.summary)
                                .font(theme.font(size: 11.5))
                                .foregroundStyle(theme.textTertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: theme.z(8))
                        if mode == current {
                            Image(systemName: "checkmark")
                                .font(theme.font(size: 11, weight: .semibold))
                                .foregroundStyle(theme.accent)
                                .frame(height: theme.z(18))
                        }
                    }
                    .padding(.horizontal, theme.z(10))
                    .padding(.vertical, theme.z(7))
                }
                .buttonStyle(RowButtonStyle(selected: false, cornerRadius: theme.z(7), raised: true))
                .disabled(unavailable != nil)
                .opacity(unavailable != nil ? 0.55 : 1)
            }
            HLine(color: theme.border)
                .padding(.vertical, theme.z(4))
                .padding(.horizontal, theme.z(6))
            Text("Shift-Tab switches modes")
                .font(theme.font(size: 11))
                .foregroundStyle(theme.textTertiary)
                .padding(.horizontal, theme.z(10))
                .padding(.bottom, theme.z(4))
        }
        .padding(theme.z(6))
        .frame(width: theme.z(300))
        .background(theme.popover)
    }
}

/// Model picker without a session (the schedule editor): the same folders by maker as the composer's picker
/// (`ModelPickerView`), where a pick only sets the model.
struct ModelMenuContent: View {
    let models: [ModelInfo]
    let current: ModelRef?
    /// From `EngineModelBilling`; nil treats Claude and Google plans as subscriptions and everything else as keys.
    let billing: [String: ModelBilling]?
    let onSelect: (ModelRef) -> Void

    init(models: [ModelInfo], current: ModelRef?, billing: [String: ModelBilling]? = nil, onSelect: @escaping (ModelRef) -> Void) {
        self.models = models
        self.current = current
        self.billing = billing
        self.onSelect = onSelect
    }

    var body: some View {
        ModelPickerView(models: models, billing: billing, current: current, context: nil, onPick: onSelect)
    }
}

/// Effort levels the model accepts, with a check on the current one.
struct EffortMenuContent: View {
    let levels: [EffortLevel]
    let current: EffortLevel?
    let onSelect: (EffortLevel) -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.z(2)) {
            Text("Effort")
                .font(theme.font(size: 11, weight: .semibold))
                .foregroundStyle(theme.textTertiary)
                .padding(.horizontal, theme.z(10))
                .padding(.top, theme.z(6))
                .padding(.bottom, theme.z(2))
            ForEach(levels, id: \.self) { level in
                Button {
                    onSelect(level)
                } label: {
                    HStack {
                        Text(level.label)
                            .font(theme.font(size: 13))
                            .foregroundStyle(theme.textPrimary)
                        Spacer(minLength: theme.z(16))
                        if level == current {
                            Image(systemName: "checkmark")
                                .font(theme.font(size: 11, weight: .semibold))
                                .foregroundStyle(theme.accent)
                        }
                    }
                    .padding(.horizontal, theme.z(10))
                    .padding(.vertical, theme.z(6))
                }
                .buttonStyle(RowButtonStyle(raised: true))
            }
        }
        .padding(theme.z(6))
        .frame(width: theme.z(180))
        .background(theme.popover)
    }
}

/// The `/` menu above the composer: Ensemble's commands, the engine's commands, then skills.
/// Arrow keys move, Return picks, Tab completes, Esc closes (handled by the composer).
struct SlashCommandMenu: View {
    let commands: [SlashCommand]
    let selection: Int
    let onHover: (Int) -> Void
    let onPick: (SlashCommand) -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        ScrollViewReader { proxy in
            AdaptiveScroll(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(commands.enumerated()), id: \.element.id) { index, command in
                        if index == 0 || commands[index - 1].source != command.source {
                            Text(title(command.source))
                                .font(theme.font(size: 11, weight: .semibold))
                                .foregroundStyle(theme.textTertiary)
                                .padding(.horizontal, theme.z(12))
                                .padding(.top, theme.z(index == 0 ? 8 : 12))
                                .padding(.bottom, theme.z(4))
                        }
                        row(command, selected: index == selection)
                            .id(command.id)
                            .onHover { if $0 { onHover(index) } }
                            .onTapGesture { onPick(command) }
                            .help(command.disabledReason ?? "")
                    }
                }
                .padding(.bottom, theme.z(6))
            }
            // Ten 30 pt rows and the bottom padding, so the list never ends through the middle of a row.
            .frame(maxHeight: theme.z(306))
            .fixedSize(horizontal: false, vertical: true)
            .clipped()
            .onChange(of: selection) {
                if commands.indices.contains(selection) { proxy.scrollTo(commands[selection].id) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: theme.z(12), style: .continuous).fill(theme.popover))
        .overlay(RoundedRectangle(cornerRadius: theme.z(12), style: .continuous).strokeBorder(theme.border))
        .shadow(color: .black.opacity(theme.isDark ? 0.35 : 0.12), radius: theme.z(14), y: theme.z(4))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Commands")
    }

    private func row(_ command: SlashCommand, selected: Bool) -> some View {
        HStack(spacing: theme.z(10)) {
            Image(systemName: command.symbol)
                .font(theme.font(size: 12))
                .foregroundStyle(selected ? theme.textPrimary : theme.textSecondary)
                .frame(width: theme.z(18))
            Text("/\(command.name)")
                .font(theme.font(size: 13, weight: .medium, design: .monospaced))
                .foregroundStyle(theme.textPrimary)
            if let hint = command.argumentHint {
                Text(hint)
                    .font(theme.font(size: 12, design: .monospaced))
                    .foregroundStyle(theme.textTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: theme.z(12))
            Text(command.summary)
                .font(theme.font(size: 12.5))
                .foregroundStyle(theme.textSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, theme.z(12))
        .frame(height: theme.z(30))
        .background(
            RoundedRectangle(cornerRadius: theme.z(7), style: .continuous)
                .fill(selected ? theme.raisedSelection : .clear)
                .padding(.horizontal, theme.z(4))
        )
        .opacity(command.disabledReason == nil ? 1 : 0.45)
        .contentShape(Rectangle())
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(command.disabledReason ?? "")
    }

    private func title(_ source: SlashCommand.Source) -> String {
        switch source {
        case .ensemble: "Ensemble"
        case .engineCommand: "Commands"
        case .engineSkill: "Skills"
        }
    }
}

/// What the composer's More menu holds: the controls the row moved out to fit a narrow pane.
struct ComposerMoreItems: Equatable {
    var effort = false
    var fast = false
    var workInCopy = false
    var attach = false
    var keepAwake = false
    var promptLibrary = false

    var isEmpty: Bool { !(effort || fast || workInCopy || attach || keepAwake || promptLibrary) }

    /// "Effort, Fast mode, Attach files": the tooltip says what is inside.
    var summary: String {
        [effort ? "Effort" : nil, fast ? "Fast mode" : nil, workInCopy ? "Work in a copy" : nil,
         attach ? "Attach files" : nil, promptLibrary ? "Prompt library" : nil, keepAwake ? "Keep Mac awake" : nil]
            .compactMap { $0 }
            .joined(separator: ", ")
    }
}

/// The "..." button in a narrow composer's row: the app's own menu with the effort levels, fast mode, the "Work in a
/// copy" switch, Attach files, the Prompt library and the Keep awake switches, whichever the row moved out. Its icon
/// turns accent while fast mode is on inside it.
struct ComposerMoreMenu: View {
    let store: SessionStore
    let session: SessionModel
    let window: WindowState
    let items: ComposerMoreItems
    let options: ModelOptions?
    let onAttach: () -> Void
    /// Opens the Prompt library, after the menu has closed (the library's popover opens from this button).
    var onPromptLibrary: () -> Void = {}
    @Environment(\.theme) private var theme
    @Environment(PowerController.self) private var power: PowerController?
    @State private var hovering = false
    @State private var open = false

    private var fastOn: Bool { items.fast && session.fastMode }

    var body: some View {
        Button {
            open.toggle()
        } label: {
            Image(systemName: "ellipsis")
                .font(theme.font(size: 13.5, weight: .medium))
                .foregroundStyle(fastOn ? theme.accent : theme.textSecondary)
                .frame(width: theme.z(30), height: theme.z(30))
                .background(Circle().fill(fastOn ? theme.accent.opacity(0.14) : (hovering || open ? theme.hover : .clear)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { hovering = $0 }
        .help("More: \(items.summary)" + (fastOn ? ". Fast mode is on" : ""))
        .accessibilityLabel("More")
        .accessibilityValue(items.summary)
        .appMenu(isPresented: $open, width: 320) { sections }
    }

    /// What the menu holds now, read again whenever a switch inside it flips.
    private var sections: [AppMenuSection] {
        let id = session.id
        let copyBlocked = store.worktreeSwitchUnavailableReason(id)
        let holder = PowerHolderID.session(id)
        return ComposerMoreMenu.sections(
            items: items,
            effortLevels: options?.effortLevels ?? [],
            effort: session.effort ?? options?.defaultEffort,
            fastMode: session.fastMode,
            workInCopy: store.isInWorktree(id),
            workInCopyBlocked: copyBlocked ?? (store.worktrees.busy.contains(id) ? "Switching the copy" : nil),
            keepAwake: power.map { $0.level(for: holder).keepAwake },
            lidLock: power.flatMap { $0.hasLid ? $0.level(for: holder).lidLock : nil },
            actions: ComposerMoreActions(
                setEffort: { level in Task { await store.setEffort(level, for: id) } },
                setFastMode: { on in Task { await store.setFastMode(on, for: id) } },
                setWorkInCopy: { on in WorktreeStatusControls.setWorkInCopy(on, session: session, store: store, window: window) },
                attach: onAttach,
                openPromptLibrary: onPromptLibrary,
                setKeepAwake: { on in power?.setKeepAwake(on, for: holder) },
                setLidLock: { on in power?.setLidLock(on, for: holder) }))
    }

    /// The menu's rows: Effort with a check on the level in use, the switches, then Attach files, the Prompt library
    /// and the Keep awake switches. A switch that cannot be used now is greyed out and says why.
    static func sections(items: ComposerMoreItems, effortLevels: [EffortLevel], effort: EffortLevel?, fastMode: Bool,
                         workInCopy: Bool, workInCopyBlocked: String?, keepAwake: Bool?, lidLock: Bool?,
                         actions: ComposerMoreActions) -> [AppMenuSection] {
        var sections: [AppMenuSection] = []
        if items.effort, !effortLevels.isEmpty {
            sections.append(AppMenuSection(id: "effort", title: "Effort", items: effortLevels.map { level in
                AppMenuItem(id: "effort." + level.rawValue, title: level.label, mark: level == effort ? .check : .none) {
                    actions.setEffort(level)
                }
            }))
        }
        var switches: [AppMenuItem] = []
        if items.fast {
            switches.append(AppMenuItem(id: "fast", title: "Fast mode", symbol: "bolt", mark: .toggle(fastMode)) {
                actions.setFastMode(!fastMode)
            })
        }
        if items.workInCopy {
            switches.append(AppMenuItem(id: "copy", title: "Work in a copy (Git worktree)", symbol: "square.on.square",
                                        mark: .toggle(workInCopy), enabled: workInCopyBlocked == nil,
                                        help: workInCopyBlocked) {
                actions.setWorkInCopy(!workInCopy)
            })
        }
        sections.append(AppMenuSection(id: "switches", items: switches))
        var more: [AppMenuItem] = []
        if items.attach {
            more.append(AppMenuItem(id: "attach", title: "Attach files\u{2026}", symbol: "paperclip", action: actions.attach))
        }
        if items.promptLibrary {
            // The library's search field takes the keyboard.
            more.append(AppMenuItem(id: "prompts", title: "Prompt library\u{2026}", symbol: "text.book.closed", movesKeyboard: true,
                                    action: actions.openPromptLibrary))
        }
        if items.keepAwake, let keepAwake {
            more.append(AppMenuItem(id: "awake", title: "Keep Mac awake", symbol: "cup.and.saucer", mark: .toggle(keepAwake)) {
                actions.setKeepAwake(!keepAwake)
            })
            if let lidLock {
                more.append(AppMenuItem(id: "lid", title: "Keep running with the lid closed", symbol: "laptopcomputer",
                                        mark: .toggle(lidLock)) {
                    actions.setLidLock(!lidLock)
                })
            }
        }
        sections.append(AppMenuSection(id: "more", items: more))
        return sections.filter { !$0.items.isEmpty }
    }
}

/// What the More menu's rows do.
struct ComposerMoreActions {
    var setEffort: (EffortLevel) -> Void = { _ in }
    var setFastMode: (Bool) -> Void = { _ in }
    var setWorkInCopy: (Bool) -> Void = { _ in }
    var attach: () -> Void = {}
    var openPromptLibrary: () -> Void = {}
    var setKeepAwake: (Bool) -> Void = { _ in }
    var setLidLock: (Bool) -> Void = { _ in }
}
