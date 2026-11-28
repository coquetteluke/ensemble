import SwiftUI
import EnsembleKit

/// "Rooms" section for the app sidebar, styled like its Pinned and Sessions sections: each room with its mode icon,
/// agent colour dots, and a needs-you badge, running spinner, paused icon or age. The header collapses the section
/// and its + opens the New room screen. A secondary click on a room opens its menu (`RoomRowMenu`).
struct RoomsSidebarSection: View {
    let controller: RoomsController
    /// The sidebar's search text: only rooms whose title, folder or agent names match are listed.
    var search = ""
    /// True while the window shows a room (so the selected row is highlighted).
    var isShowingRoom: Bool
    let onSelect: (UUID) -> Void
    var onNewRoom: () -> Void = {}
    var collapsed = false
    var onToggle: () -> Void = {}
    /// After Delete room: the window drops the room's tab, so Next Tab does not land on it.
    var onDeleted: (UUID) -> Void = { _ in }

    @Environment(\.theme) private var theme
    @State private var newHovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: theme.z(1)) {
            SidebarSectionHeader(title: "Rooms", collapsed: collapsed, onToggle: onToggle) {
                Button(action: onNewRoom) {
                    Image(systemName: "plus")
                        .font(theme.font(size: 11, weight: .semibold))
                        .foregroundStyle(newHovering ? theme.textPrimary : theme.textTertiary)
                        .frame(width: theme.z(20), height: theme.z(20))
                        .background(
                            RoundedRectangle(cornerRadius: theme.z(5), style: .continuous)
                                .fill(newHovering ? theme.hover : .clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { newHovering = $0 }
                .help("New room (Shift-Command-N)")
                .accessibilityLabel("New room")
            }
            if !collapsed {
                ForEach(Self.matching(controller.rooms, search)) { room in
                    RoomSidebarRow(room: room,
                                   selected: isShowingRoom && controller.selectedRoomID == room.id,
                                   running: controller.isRunning(room.id),
                                   needsYou: controller.needsYouCount(room.id)) {
                        onSelect(room.id)
                    }
                    .modifier(RoomRowMenu(room: room, controller: controller, onDeleted: onDeleted))
                }
                if controller.rooms.isEmpty && search.isEmpty {
                    Button(action: onNewRoom) {
                        HStack(spacing: theme.z(6)) {
                            Image(systemName: "plus")
                                .font(theme.font(size: 9.5, weight: .bold))
                                .foregroundStyle(theme.accent)
                                .frame(width: theme.z(16), height: theme.z(16))
                                .background(Circle().fill(theme.accent.opacity(theme.isDark ? 0.16 : 0.12)))
                            Text("New room")
                                .font(theme.font(size: 13))
                                .foregroundStyle(theme.textSecondary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, theme.z(9))
                        .frame(maxWidth: .infinity, minHeight: theme.z(30), alignment: .leading)
                    }
                    .buttonStyle(RowButtonStyle(cornerRadius: theme.z(7)))
                    .help("Create a room for multiple agents (Shift-Command-N)")
                }
            }
        }
    }

    /// Rooms whose title, folder name or an agent's name contains `search` (all of them when it is empty).
    static func matching(_ rooms: [RoomState], _ search: String) -> [RoomState] {
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return rooms }
        return rooms.filter { room in
            ([room.spec.title, Format.folderName(room.spec.directory)] + room.spec.agents.map(\.name))
                .contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }
}

/// A sidebar room's menu on a secondary click: Show folder in Finder, the two Keep awake switches, and Delete room,
/// which asks in the same popover. Up, Down and Return work while it is open; Return answers the question.
struct RoomRowMenu: ViewModifier {
    let room: RoomState
    let controller: RoomsController
    var onDeleted: (UUID) -> Void = { _ in }
    @Environment(PowerController.self) private var power: PowerController?
    /// The rows have given way to "Delete this room?".
    @State private var confirmingDelete = false
    @State private var keys = AppMenuKeys()

    static let deleteID = "delete"

    func body(content: Content) -> some View {
        content.secondaryClickMenu("Room menu", onKey: { key, dismiss in
            if confirmingDelete {
                // Return deletes and Escape (taken by the popover) backs out; nothing else reaches the window.
                if QuestionKeys.answer(for: key) == .confirm { delete(dismiss) }
                return true
            }
            if MenuNavigation.move(for: key) == .activate, keys.highlighted == Self.deleteID {
                confirmingDelete = true
                return true
            }
            return keys.handle(key, sections: Self.sections(room, power: power, onDelete: {}), dismiss: dismiss)
        }, onOpen: {
            // The menu always opens on its rows, never on a question left from last time.
            confirmingDelete = false
            keys.highlighted = nil
        }) { dismiss in
            // One container around both, so it goes only when the popover closes, not when the rows give way.
            VStack(spacing: 0) {
                if confirmingDelete {
                    QuestionCard(question: Self.deleteQuestion(room), width: 260,
                                 onCancel: { dismiss() }, onConfirm: { delete(dismiss) })
                } else {
                    RoomMenuRows(room: room, power: power, keys: keys) { item in
                        if item.id == Self.deleteID {
                            confirmingDelete = true
                        } else {
                            AppMenuKeys.pick(item, dismiss: dismiss)
                        }
                    }
                }
            }
            .onDisappear { confirmingDelete = false }
        }
    }

    private func delete(_ dismiss: MenuDismiss) {
        dismiss()
        controller.delete(room.id)
        onDeleted(room.id)
    }

    /// The rows: the folder, the switches (the lid one only on a Mac with a lid), and Delete room.
    static func sections(_ room: RoomState, power: PowerController?, onDelete: @escaping () -> Void) -> [AppMenuSection] {
        let holder = PowerHolderID.room(room.id)
        var switches: [AppMenuItem] = []
        if let power {
            let level = power.level(for: holder)
            switches.append(AppMenuItem(id: "awake", title: "Keep Mac awake", symbol: "cup.and.saucer", mark: .toggle(level.keepAwake)) {
                power.setKeepAwake(!power.level(for: holder).keepAwake, for: holder)
            })
            if power.hasLid {
                switches.append(AppMenuItem(id: "lid", title: "Run with lid closed", symbol: "laptopcomputer", mark: .toggle(level.lidLock),
                                            help: "Keep running with the lid closed") {
                    power.setLidLock(!power.level(for: holder).lidLock, for: holder)
                })
            }
        }
        return [
            AppMenuSection(id: "folder", items: [
                AppMenuItem(id: "reveal", title: "Show folder in Finder", symbol: "folder") { revealInFinder(room.spec.directory) },
            ]),
            AppMenuSection(id: "power", items: switches),
            AppMenuSection(id: "delete", items: [
                AppMenuItem(id: deleteID, title: "Delete room\u{2026}", symbol: "trash", destructive: true, action: onDelete),
            ]),
        ]
    }

    /// "Delete this room?": the board and settings go, the agents' sessions move to Archived.
    static func deleteQuestion(_ room: RoomState) -> AppQuestion {
        AppQuestion(title: "Delete this room?",
                    message: "\u{201C}\(room.spec.title)\u{201D}: the board and the room's settings are removed, and its "
                        + "terminal tabs close. The agents' sessions move to Archived.",
                    confirmTitle: "Delete room", destructive: true)
    }
}

/// The room menu's rows, read inside the popover so a switch flipped there redraws there.
struct RoomMenuRows: View {
    let room: RoomState
    let power: PowerController?
    let keys: AppMenuKeys
    let onPick: (AppMenuItem) -> Void

    var body: some View {
        AppMenuList(sections: RoomRowMenu.sections(room, power: power, onDelete: {}), width: 240, highlighted: keys.highlighted,
                    onPick: onPick)
    }
}

/// One room in the sidebar.
struct RoomSidebarRow: View {
    let room: RoomState
    let selected: Bool
    let running: Bool
    let needsYou: Int
    let action: () -> Void
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        let dotRing = selected ? theme.selection : (hovering ? theme.hover : theme.sidebar)
        let agents = room.spec.agents
        Button(action: action) {
            HStack(spacing: theme.z(6)) {
                // The icon column lines the title up with session titles in the sections below.
                // Scaled to fit: the three-person symbol is wider than the column and used to spill out of it.
                Image(systemName: room.spec.mode.symbolName)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(selected ? theme.textPrimary : theme.textTertiary)
                    .frame(width: theme.z(14), height: theme.z(11))
                Text(room.spec.title)
                    .font(theme.font(size: 13))
                    .foregroundStyle(selected ? theme.textPrimary : theme.textSidebar)
                    .lineLimit(1)
                    .padding(.trailing, theme.z(2))
                if !agents.isEmpty {
                    HStack(spacing: theme.z(3)) {
                        AgentDots(colors: agents.map(\.colorHex), size: 7, maxCount: 4, ring: dotRing)
                        if agents.count > 4 {
                            Text("+\(agents.count - 4)")
                                .font(theme.font(size: 10.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(theme.textTertiary)
                        }
                    }
                    .fixedSize()
                }
                Spacer(minLength: theme.z(6))
                trailing
                    .fixedSize()
            }
            .padding(.leading, theme.z(10))
            .padding(.trailing, theme.z(10))
            .frame(height: theme.z(30))
        }
        .buttonStyle(RowButtonStyle(selected: selected, cornerRadius: theme.z(7), accentBar: true))
        .onHover { hovering = $0 }
        .help(helpText)
        .accessibilityLabel(accessibilityText)
    }

    @ViewBuilder private var trailing: some View {
        if needsYou > 0 {
            CountBadge(needsYou)
        } else if running {
            Spinner(size: 11)
                .frame(width: theme.z(17))
        } else if room.isPaused || room.phase.isRunning {
            Image(systemName: "pause.circle")
                .font(theme.font(size: 11.5))
                .foregroundStyle(theme.textTertiary)
                .frame(width: theme.z(17))
                .help("Paused")
        } else {
            Text(Format.relative(room.board.last?.date ?? room.spec.created))
                .font(theme.font(size: 11.5).monospacedDigit())
                .foregroundStyle(theme.textTertiary)
                .lineLimit(1)
        }
    }

    private var helpText: String {
        let count = room.spec.agents.count
        let noun = count == 1 ? "agent" : "agents"
        return "\(room.spec.title) (\(room.spec.mode.label), \(count) \(noun)) \u{00B7} \(Format.abbreviatedPath(room.spec.directory))"
    }

    private var accessibilityText: String {
        var parts = [room.spec.title, room.spec.mode.label]
        if needsYou > 0 { parts.append("\(needsYou) waiting for you") }
        if running { parts.append("running") }
        return parts.joined(separator: ", ")
    }
}
