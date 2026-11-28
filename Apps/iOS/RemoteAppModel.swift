import EnsembleKit
import SwiftUI
import UIKit

/// A chat to show: a session, or a room's transcript (same id as its Session Hub row).
struct ChatRoute: Hashable {
    var sessionID: String
    var title: String
}

/// Top-level screens. On the outer screen these are tabs; on the inner screen Hub and Rooms share the
/// sidebar and Usage and Settings show in the detail column.
enum RemoteTab: String, Hashable {
    case hub, rooms, usage, settings
}

/// Holds the pairing (in the Keychain), the live client, and every bit of UI state that must survive the
/// layout switching between the outer and inner screen of a foldable iPhone: the selected screen, the open
/// chat, composer drafts and scroll positions. Views read and write these instead of their own @State.
@MainActor @Observable
final class RemoteAppModel {
    private(set) var client: RemoteClient?
    @ObservationIgnored private var fontSync: FontSyncClient?
    @ObservationIgnored private var fontSyncTask: Task<Void, Never>?
    private(set) var isDemo = false
    private let store = RemotePairingStore()
    /// Local notifications for what needs you, from the live connection.
    @ObservationIgnored private var notifier: RemoteNotifier!
    /// True while the app is in front (notifications for the chat on screen are not shown then).
    @ObservationIgnored private var isActive = true
    @ObservationIgnored private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private var backgroundStop: Task<Void, Never>?
    /// How long the connection stays up after the app leaves the screen, for alerts. iOS gives about 30 seconds.
    static let backgroundAlertTime: Duration = .seconds(25)

    // MARK: Navigation and per-chat UI state

    var tab: RemoteTab = .hub {
        didSet { if tab == .hub || tab == .rooms { listTab = tab } }
    }
    /// Hub or Rooms: what the sidebar lists on the inner screen, and the tab a chat was opened from.
    private(set) var listTab: RemoteTab = .hub
    var hubPath: [ChatRoute] = [] {
        didSet { if hubPath.count < oldValue.count { closeChatLeftBehind() } }
    }
    var roomsPath: [ChatRoute] = [] {
        didSet { if roomsPath.count < oldValue.count { closeChatLeftBehind() } }
    }
    /// Unsent composer text per chat.
    var drafts: [String: String] = [:]
    /// Unsent photos and files per chat, kept across Duo fold/unfold and rotation.
    var pendingAttachments: [String: [StagedRemoteAttachment]] = [:]
    /// `@agent` picked in the room composer, per chat.
    var addressees: [String: String] = [:]
    /// Transcript row at the bottom of the screen, per chat, so the position survives a layout change.
    var scrollAnchors: [String: String] = [:]

    /// The chat shown for the current list (Hub or Rooms).
    var selectedChat: ChatRoute? {
        listTab == .rooms ? roomsPath.last : hubPath.last
    }

    /// Going back from a chat: once neither stack holds the open chat, the Mac stops streaming it, so its tokens stop
    /// crossing the relay. A fold or unfold keeps the stacks, and a replaced session keeps their length, so neither
    /// closes anything.
    private func closeChatLeftBehind() {
        guard let client, let open = client.openSessionID,
              !hubPath.contains(where: { $0.sessionID == open }),
              !roomsPath.contains(where: { $0.sessionID == open }) else { return }
        client.closeOpenSession()
    }

    /// Opens a chat from the Hub or Rooms list.
    func open(_ route: ChatRoute, from list: RemoteTab) {
        if list == .rooms { roomsPath = [route] } else { hubPath = [route] }
        tab = list == .rooms ? .rooms : .hub
        notifier?.clear(sessionID: route.sessionID)
    }

    /// Opens the chat a notification is about: a room from the Rooms tab, a session from the Hub.
    func openFromNotification(_ sessionID: String) {
        guard let client else { return }
        if let room = client.rooms.first(where: { $0.sessionID == sessionID }) {
            open(ChatRoute(sessionID: room.sessionID, title: room.title), from: .rooms)
        } else {
            open(ChatRoute(sessionID: sessionID, title: client.sessions.first { $0.id == sessionID }?.title ?? ""), from: .hub)
        }
    }

    /// True when that chat is on screen in the app in front.
    func isShowing(_ sessionID: String) -> Bool {
        isActive && (tab == .hub || tab == .rooms) && selectedChat?.sessionID == sessionID
    }

    /// Switches the sidebar between Hub and Rooms (inner screen) without leaving Usage or Settings.
    func showList(_ list: RemoteTab) {
        let target: RemoteTab = list == .rooms ? .rooms : .hub
        listTab = target
        if tab == .hub || tab == .rooms {
            tab = target
        }
    }

    init() {
        notifier = RemoteNotifier(isShowing: { [weak self] id in self?.isShowing(id) ?? false },
                                  open: { [weak self] id in self?.openFromNotification(id) })
        notifier.install()
        let args = ProcessInfo.processInfo.arguments
        #if DEBUG
        // Launch arguments for screenshots without tapping: -tab rooms, -open <sessionID>, -pairingCode <code>.
        let defaults = UserDefaults.standard
        if let raw = defaults.string(forKey: "tab"), let t = RemoteTab(rawValue: raw) { tab = t }
        if let id = defaults.string(forKey: "open") { open(ChatRoute(sessionID: id, title: ""), from: tab == .rooms ? .rooms : .hub) }
        if let code = defaults.string(forKey: "pairingCode"), (try? pair(with: code)) != nil { return }
        #endif
        if args.contains("-demo") {
            startDemo()
        } else if let saved = store.load() {
            connect(saved)
        }
    }

    /// Reads a pairing code (scanned or pasted), saves it and connects. A new code for the same Mac keeps the client
    /// and the open chats; another Mac, or leaving the demo, starts afresh so nothing of the last one stays on screen.
    func pair(with code: String) throws {
        let pairing = try RemotePairing(code: code)
        let previous = store.load()
        try store.save(pairing)
        isDemo = false
        if let client, !client.isInProcess, let previous, Self.isSameMac(previous, pairing) {
            client.updatePairing(pairing)
            client.reconnectNow()
        } else {
            if client != nil { resetNavigation() }
            connect(pairing)
        }
    }

    /// Two pairing codes from one Mac: the same token (the Mac keeps it until pairing is reset) or the same relay
    /// mailbox.
    private static func isSameMac(_ a: RemotePairing, _ b: RemotePairing) -> Bool {
        if a.token == b.token { return true }
        guard let mailbox = a.relay?.mailbox else { return false }
        return mailbox == b.relay?.mailbox
    }

    /// Forgets the Mac.
    func unpair() {
        client?.stop()
        client = nil
        followFonts(nil)
        isDemo = false
        resetNavigation()
        try? store.delete()
    }

    /// Leaves the demo: back to the saved Mac when there is one (Try Demo in Settings keeps the pairing), else to
    /// pairing.
    func leaveDemo() {
        guard let saved = store.load() else {
            unpair()
            return
        }
        resetNavigation()
        isDemo = false
        connect(saved)
    }

    private func resetNavigation() {
        hubPath = []
        roomsPath = []
        drafts = [:]
        pendingAttachments = [:]
        addressees = [:]
        scrollAnchors = [:]
        tab = .hub
    }

    /// Shows sample data with no Mac, to try the app.
    func startDemo() {
        client?.stop()
        if client != nil { resetNavigation() }
        let demo = RemoteClient(inProcessHost: DemoRemoteHost(data: .showcase()), macName: "Demo Mac")
        configure(demo)
        demo.start()
        client = demo
        followFonts(nil)
        isDemo = true
    }

    func scenePhaseChanged(_ phase: ScenePhase) {
        isActive = phase == .active
        guard let client, !client.isInProcess else { return }
        switch phase {
        case .active:
            endBackgroundTime()
            if !client.state.isConnected { client.reconnectNow() }
        case .background:
            // iOS suspends sockets in the background. With alerts on, stay connected for the short time iOS allows so
            // what needs you still arrives as a notification; then close cleanly and reconnect on return.
            if RemoteNotifier.enabled && client.state.isConnected {
                keepConnectedBriefly()
            } else {
                client.stop()
            }
        default:
            break
        }
    }

    private func keepConnectedBriefly() {
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Ensemble alerts") { [weak self] in
            MainActor.assumeIsolated { self?.stopForBackground() }
        }
        let time = Self.backgroundAlertTime
        backgroundStop = Task { [weak self] in
            try? await Task.sleep(for: time)
            guard !Task.isCancelled else { return }
            self?.stopForBackground()
        }
    }

    /// The background time is up: close the connection and let iOS suspend the app.
    private func stopForBackground() {
        client?.stop()
        endBackgroundTime()
    }

    private func endBackgroundTime() {
        backgroundStop?.cancel()
        backgroundStop = nil
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
    }

    /// Connects client callbacks for alerts and session replacements (for example cross-engine restarts).
    private func configure(_ client: RemoteClient) {
        client.onAlert = { [weak self] alert in self?.notifier.post(alert) }
        client.onSessionReplaced = { [weak self] oldSessionID, newSession in
            self?.handleSessionReplaced(oldSessionID: oldSessionID, newSession: newSession)
        }
    }

    /// Rewrites navigation routes and migrates per-chat UI state when a session is replaced on the Mac.
    private func handleSessionReplaced(oldSessionID: String, newSession: SessionSummary) {
        guard oldSessionID != newSession.id else { return }
        let replacementTitle = newSession.title
        hubPath = hubPath.map { route in
            guard route.sessionID == oldSessionID else { return route }
            return ChatRoute(sessionID: newSession.id, title: replacementTitle.isEmpty ? route.title : replacementTitle)
        }
        roomsPath = roomsPath.map { route in
            guard route.sessionID == oldSessionID else { return route }
            return ChatRoute(sessionID: newSession.id, title: replacementTitle.isEmpty ? route.title : replacementTitle)
        }
        if let draft = drafts.removeValue(forKey: oldSessionID), drafts[newSession.id] == nil {
            drafts[newSession.id] = draft
        }
        if let staged = pendingAttachments.removeValue(forKey: oldSessionID), pendingAttachments[newSession.id] == nil {
            pendingAttachments[newSession.id] = staged
        }
        if let addressee = addressees.removeValue(forKey: oldSessionID), addressees[newSession.id] == nil {
            addressees[newSession.id] = addressee
        }
        if let anchor = scrollAnchors.removeValue(forKey: oldSessionID), scrollAnchors[newSession.id] == nil {
            scrollAnchors[newSession.id] = anchor
        }
        notifier?.clear(sessionID: oldSessionID)
    }

    private func connect(_ pairing: RemotePairing) {
        client?.stop()
        let c = RemoteClient(pairing: pairing, deviceName: UIDevice.current.name, deviceID: Self.deviceID(), pairingStore: store)
        configure(c)
        c.start()
        client = c
        followFonts(c)
        if RemoteNotifier.enabled { Task { await RemoteNotifier.requestAuthorization() } }
    }

    /// Keeps the font choices and the added fonts in step with the paired Mac (`FontSync`). Not in the demo.
    private func followFonts(_ client: RemoteClient?) {
        fontSyncTask?.cancel()
        fontSyncTask = nil
        fontSync = nil
        guard let client, !client.isInProcess else { return }
        let sync = FontSyncClient(transport: client)
        fontSync = sync
        fontSyncTask = sync.follow(client)
    }

    private static func deviceID() -> String {
        let key = "remote.deviceID"
        if let id = UserDefaults.standard.string(forKey: key) { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: key)
        return id
    }
}
