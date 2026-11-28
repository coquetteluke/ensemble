import SwiftUI
import EnsembleKit

/// A screen the centre of the window shows in place of its page, where a sheet or extra window used to open:
/// Import Claude sessions, New room, Add agents to a room, and a full-size Visual. One at a time; going to another
/// page or session closes it unless it is busy.
enum CenterPage: Equatable {
    case importClaude
    case newRoom
    case promoteToRoom(sessionID: String)
    case visual(source: String, kind: WidgetDocument.Kind)

    /// The screen to show: an import first (it can be running), then a new room, then turning a session into a room,
    /// then a full-size visual.
    static func open(importing: Bool, newRoom: Bool, promoting: String?,
                     visual: (source: String, kind: WidgetDocument.Kind)? = nil) -> CenterPage? {
        if importing { return .importClaude }
        if newRoom { return .newRoom }
        if let promoting { return .promoteToRoom(sessionID: promoting) }
        if let visual { return .visual(source: visual.source, kind: visual.kind) }
        return nil
    }

    var title: String {
        switch self {
        case .importClaude: "Import Claude sessions"
        case .newRoom: "New room"
        case .promoteToRoom: "Add agents to a room"
        case .visual: "Visual"
        }
    }
}

/// The window's own part of the screens above: which session is being turned into a room, whether that is under
/// way, and any visual opened full size. (An import is `ClaudeImportCenter`'s; a new room is `RoomsController.showNewRoom`.)
@MainActor
@Observable
final class CenterPages {
    /// The session the Add agents screen is for, while it is open.
    var promotingSessionID: String?
    /// The room is being made: the screen stays until it is done.
    var promoting = false
    /// The New room screen is making its room: it stays until that is done.
    var creatingRoom = false
    /// A ```widget visual or SVG opened full size inside the window (replaces a separate NSWindow).
    var visual: (source: String, kind: WidgetDocument.Kind)?

    init(promotingSessionID: String? = nil) {
        self.promotingSessionID = promotingSessionID
    }

    /// Closes the open screen when the window goes elsewhere, unless it is in the middle of something (an import
    /// running, a room being made), which it then finishes in view.
    func closeIdle(rooms: RoomsController?) {
        let imports = ClaudeImportCenter.shared
        if let model = imports.model, model.phase != .importing { imports.model = nil }
        if rooms?.showNewRoom == true, !creatingRoom { rooms?.showNewRoom = false }
        if !promoting { promotingSessionID = nil }
        visual = nil
    }
}

/// The screen for a `CenterPage`, under its own title row with Back.
struct CenterPageView: View {
    let page: CenterPage
    let store: SessionStore
    let window: WindowState
    let rooms: RoomsController?
    let pages: CenterPages?
    @Environment(\.theme) private var theme

    private var leadingInset: CGFloat { window.showSidebar ? 0 : 110 }

    var body: some View {
        switch page {
        case .importClaude:
            if let model = ClaudeImportCenter.shared.model {
                InWindowPage(title: page.title, leadingInset: leadingInset, scrolls: false,
                             canClose: model.phase != .importing, onClose: closeImport) {
                    ClaudeImportSheet(model: model, onClose: closeImport, showsTitle: false)
                }
            }
        case .newRoom:
            if let rooms {
                InWindowPage(title: page.title, leadingInset: leadingInset, canClose: !(pages?.creatingRoom ?? false),
                             onClose: { rooms.showNewRoom = false }) {
                    NewRoomSheet(controller: rooms, recentFolders: store.projects.map(\.directory), onCreated: { id in
                        window.openRoom(id, rooms: rooms)
                    }, onClose: { rooms.showNewRoom = false }, showsTitle: false,
                    isCreating: pages.map { Bindable($0).creatingRoom })
                }
            }
        case .promoteToRoom(let sessionID):
            if let pages, let session = store.session(sessionID), let rooms = rooms ?? RoomsController.live ?? AgentToolsCenter.shared.rooms {
                InWindowPage(title: page.title, leadingInset: leadingInset, canClose: !pages.promoting,
                             onClose: { pages.promotingSessionID = nil }) {
                    PromoteToRoomSheet(store: store, session: session, rooms: rooms, isCreating: Bindable(pages).promoting,
                                       onPromoted: { roomID in window.openRoom(roomID, rooms: rooms) },
                                       onClose: { pages.promotingSessionID = nil }, showsTitle: false)
                }
            }
        case .visual(let source, let kind):
            InWindowPage(title: page.title, leadingInset: leadingInset, scrolls: false,
                         onClose: { pages?.visual = nil }) {
                WidgetPageView(source: source, kind: kind)
            }
        }
    }

    private func closeImport() {
        ClaudeImportCenter.shared.model = nil
    }
}
