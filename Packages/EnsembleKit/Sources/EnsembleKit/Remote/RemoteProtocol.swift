import Foundation

/// Version of the Mac/iPhone protocol. Bump when messages change incompatibly.
/// 2: challenge-response pairing check; the token is never sent.
/// 3: every frame after the handshake is encrypted (`RemoteChannel`); the welcome is the first sealed frame.
/// 4: a fresh X25519 key exchange on every connection. Both sides send an ephemeral public key, both proofs cover
///    both keys, and the shared secret goes into the channel keys, so a leaked token alone cannot open recorded traffic.
public let remoteProtocolVersion = 4
/// Oldest protocol version either side accepts. Older versions sent the token (1), plaintext frames (2), or
/// derived keys from the token alone (3).
public let remoteMinimumProtocolVersion = 4
/// Port the Mac listens on unless the user picks another.
public let remoteDefaultPort = 47823

// MARK: - Pairing

/// What the iPhone needs to reach the Mac. Encoded in the pairing QR code as JSON.
public struct RemotePairing: Codable, Hashable, Sendable {
    /// The Mac's mailbox on a relay (`RelayHost`), for reaching it from any network.
    public struct Relay: Codable, Hashable, Sendable {
        /// `wss://` address of the relay.
        public var url: String
        /// The mailbox ID (`RelayIdentity.mailboxID`).
        public var mailbox: String

        public init(url: String, mailbox: String) {
            self.url = url
            self.mailbox = mailbox
        }
    }

    /// Host names to try in order: the Tailscale MagicDNS name, the Tailscale IPs, then the LAN name. May be empty
    /// when `relay` is set.
    public var hosts: [String]
    public var port: Int
    /// Random secret shared once through the QR code.
    public var token: String
    public var macName: String
    /// Protocol version of the Mac that made the code. Codes without it decode as version 1.
    public var protocolVersion: Int
    /// The relay the Mac is reachable through. Codes without it pair direct only.
    public var relay: Relay?
    /// The relay the Mac used before `relay`, kept until a connection through the new one works.
    public var previousRelay: Relay?

    public init(hosts: [String], port: Int, token: String, macName: String, protocolVersion: Int = remoteProtocolVersion,
                relay: Relay? = nil, previousRelay: Relay? = nil) {
        self.hosts = hosts
        self.port = port
        self.token = token
        self.macName = macName
        self.protocolVersion = protocolVersion
        self.relay = relay
        self.previousRelay = previousRelay
    }

    private enum CodingKeys: String, CodingKey { case hosts, port, token, macName, protocolVersion, relay, previousRelay }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hosts = try c.decodeIfPresent([String].self, forKey: .hosts) ?? []
        port = try c.decode(Int.self, forKey: .port)
        token = try c.decode(String.self, forKey: .token)
        macName = try c.decodeIfPresent(String.self, forKey: .macName) ?? "Mac"
        protocolVersion = try c.decodeIfPresent(Int.self, forKey: .protocolVersion) ?? 1
        relay = try c.decodeIfPresent(Relay.self, forKey: .relay)
        previousRelay = try c.decodeIfPresent(Relay.self, forKey: .previousRelay)
    }

    public enum CodeError: Error, Equatable, LocalizedError {
        case unreadable
        case missingHosts
        case badPort
        case missingToken
        case badRelay

        public var errorDescription: String? {
            switch self {
            case .unreadable: "This is not an Ensemble pairing code."
            case .missingHosts: "The pairing code has no address for the Mac."
            case .badPort: "The pairing code has an invalid port."
            case .missingToken: "The pairing code has no token."
            case .badRelay: "The pairing code has an invalid relay address or mailbox."
            }
        }
    }

    /// The text put in the QR code and copied as the pairing code: compact JSON.
    public func code() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(self), let text = String(data: data, encoding: .utf8) else { return "" }
        return text
    }

    /// Reads a pairing code: the JSON from the QR code, or the same JSON in base64 or base64url.
    public init(code: String) throws {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        var data = Data(trimmed.utf8)
        if !trimmed.hasPrefix("{") {
            guard let decoded = Self.base64Data(trimmed) else { throw CodeError.unreadable }
            data = decoded
        }
        guard let pairing = try? JSONDecoder().decode(RemotePairing.self, from: data) else { throw CodeError.unreadable }
        let hosts = pairing.hosts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        // A code may have no direct hosts when it has a relay.
        let relayEmpty = pairing.relay.map { $0.url.isEmpty && $0.mailbox.isEmpty } ?? true
        guard !hosts.isEmpty || !relayEmpty else { throw CodeError.missingHosts }
        if let relay = pairing.relay {
            guard Self.isValidRelay(relay) else { throw CodeError.badRelay }
        }
        if let previousRelay = pairing.previousRelay {
            guard Self.isValidRelay(previousRelay) else { throw CodeError.badRelay }
        }
        guard (1...65535).contains(pairing.port) else { throw CodeError.badPort }
        guard !pairing.token.isEmpty else { throw CodeError.missingToken }
        self = pairing
        self.hosts = hosts
    }

    private static func isValidRelay(_ relay: Relay) -> Bool {
        guard let url = URL(string: relay.url), RelayDialer.isAllowed(url) else { return false }
        let count = relay.mailbox.utf8.count
        guard (16...128).contains(count) else { return false }
        return relay.mailbox.utf8.allSatisfy { c in
            (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || (c >= 0x30 && c <= 0x39) || c == 0x2D || c == 0x5F
        }
    }

    private static func base64Data(_ text: String) -> Data? {
        var s = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        s = s.filter { !$0.isWhitespace }
        while s.count % 4 != 0 { s.append("=") }
        return Data(base64Encoded: s)
    }

    /// WebSocket URLs for the hosts, in order.
    public var webSocketURLs: [URL] {
        hosts.compactMap { Self.webSocketURL(host: $0, port: port) }
    }

    /// `ws://host:port/ensemble`, with IPv6 literals in brackets.
    public static func webSocketURL(host: String, port: Int) -> URL? {
        var h = host
        if h.contains(":") && !h.hasPrefix("[") { h = "[\(h)]" }
        return URL(string: "ws://\(h):\(port)/ensemble")
    }
}

// MARK: - Shared payload types

/// Where a message, permission mode or interrupt goes: one session, or a whole room.
public enum RemoteTarget: Hashable, Sendable {
    case session(String)
    case room(UUID)
}

extension RemoteTarget: Codable {
    private enum CodingKeys: String, CodingKey { case kind, id }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .kind) {
        case "session": self = .session(try c.decode(String.self, forKey: .id))
        case "room": self = .room(try c.decode(UUID.self, forKey: .id))
        case let other:
            throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "Unknown target kind \(other)")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .session(let id):
            try c.encode("session", forKey: .kind)
            try c.encode(id, forKey: .id)
        case .room(let id):
            try c.encode("room", forKey: .kind)
            try c.encode(id, forKey: .id)
        }
    }
}

public enum RemoteRoomAction: String, Codable, Sendable, CaseIterable {
    case pause
    case resume
    case stop

    public var label: String {
        switch self {
        case .pause: "Pause"
        case .resume: "Resume"
        case .stop: "Stop"
        }
    }
}

/// One agent in a room, as the phone needs it: name, colour, model and what it is doing.
public struct RemoteAgent: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    /// `providerID/modelID#variant`.
    public var model: String
    /// `#RRGGBB`.
    public var colorHex: String
    public var activity: SessionActivity
    /// The agent's own engine session, if the phone wants to open it alone.
    public var sessionID: String?
    /// True when the agent stopped at its spending cap. Absent from Macs that predate rooms on the phone.
    public var capped: Bool?

    public init(id: UUID, name: String, model: String, colorHex: String, activity: SessionActivity = .idle, sessionID: String? = nil,
                capped: Bool? = nil) {
        self.id = id
        self.name = name
        self.model = model
        self.colorHex = colorHex
        self.activity = activity
        self.sessionID = sessionID
        self.capped = capped
    }

    public init(_ spec: AgentSpec, activity: SessionActivity = .idle, sessionID: String? = nil, capped: Bool? = nil) {
        self.init(id: spec.id, name: spec.name, model: spec.model.description, colorHex: spec.colorHex,
                  activity: activity, sessionID: sessionID, capped: capped)
    }
}

// MARK: - Room decisions

/// Something a room waits on the user for, with the answers the phone may give. The Mac writes the title, text and
/// choices, so a phone shows a new kind of decision without an update; `kind` only picks the icon.
/// Added after protocol 3 shipped: older Macs never send it, and older phones ignore it.
public struct RemoteRoomDecision: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case approvePlan
        case writePlan
        case reviewStalemate
        case takeover
        case judge
        case mergeConflict
        case verdict
        case pickWinner
        /// A kind this phone does not know yet.
        case other

        public init(from decoder: any Decoder) throws {
            self = Kind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .other
        }
    }

    /// One line under the text: a plan's assignment (with its agent) or a file in a merge conflict.
    public struct Item: Codable, Hashable, Sendable {
        public var agentID: UUID?
        public var text: String

        public init(agentID: UUID? = nil, text: String) {
            self.agentID = agentID
            self.text = text
        }
    }

    /// Changes whenever the decision or what it is about changes (a new plan, another run). The Mac refuses an answer
    /// to an id that is no longer open, so the phone can never approve a plan it did not show.
    public var id: String
    public var kind: Kind
    public var title: String
    /// The agent it is about.
    public var agentID: UUID?
    /// Markdown: the plan, the last review, the reason for a takeover, the verdict.
    public var text: String?
    public var items: [Item]
    /// One line of instructions under the card.
    public var note: String?
    public var choices: [RemoteRoomChoice]
    /// False for a card that waits on nobody (a debate's verdict with Build it): it is not counted as needs you.
    public var needsYou: Bool

    public init(id: String, kind: Kind, title: String, agentID: UUID? = nil, text: String? = nil, items: [Item] = [],
                note: String? = nil, choices: [RemoteRoomChoice], needsYou: Bool = true) {
        self.id = id
        self.kind = kind
        self.title = title
        self.agentID = agentID
        self.text = text
        self.items = items
        self.note = note
        self.choices = choices
        self.needsYou = needsYou
    }

    private enum CodingKeys: String, CodingKey { case id, kind, title, agentID, text, items, note, choices, needsYou }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .other
        title = try c.decode(String.self, forKey: .title)
        agentID = try c.decodeIfPresent(UUID.self, forKey: .agentID)
        text = try c.decodeIfPresent(String.self, forKey: .text)
        items = try c.decodeIfPresent([Item].self, forKey: .items) ?? []
        note = try c.decodeIfPresent(String.self, forKey: .note)
        choices = try c.decodeIfPresent([RemoteRoomChoice].self, forKey: .choices) ?? []
        needsYou = try c.decodeIfPresent(Bool.self, forKey: .needsYou) ?? true
    }
}

/// One answer to a room decision, as a button on the phone.
public struct RemoteRoomChoice: Codable, Hashable, Sendable, Identifiable {
    public enum Style: String, Codable, Sendable {
        case primary
        case standard
        case destructive

        public init(from decoder: any Decoder) throws {
            self = Style(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .standard
        }
    }

    /// Whether the answer carries text the user writes.
    public enum Input: String, Codable, Sendable {
        case none
        case optional
        case required

        public init(from decoder: any Decoder) throws {
            self = Input(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .required
        }
    }

    /// Sent back in `RemoteRoomDecisionReply.choice`.
    public var id: String
    public var label: String
    public var style: Style
    public var input: Input
    public var placeholder: String?
    /// Text the box starts with (the plan outline when you lead).
    public var template: String?

    public init(id: String, label: String, style: Style = .standard, input: Input = .none, placeholder: String? = nil,
                template: String? = nil) {
        self.id = id
        self.label = label
        self.style = style
        self.input = input
        self.placeholder = placeholder
        self.template = template
    }

    private enum CodingKeys: String, CodingKey { case id, label, style, input, placeholder, template }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        label = try c.decode(String.self, forKey: .label)
        style = try c.decodeIfPresent(Style.self, forKey: .style) ?? .standard
        input = try c.decodeIfPresent(Input.self, forKey: .input) ?? .none
        placeholder = try c.decodeIfPresent(String.self, forKey: .placeholder)
        template = try c.decodeIfPresent(String.self, forKey: .template)
    }
}

/// The phone's answer to `RemoteRoom.decision`.
public struct RemoteRoomDecisionReply: Codable, Hashable, Sendable {
    public var roomID: UUID
    /// `RemoteRoomDecision.id` as the phone showed it.
    public var decisionID: String
    /// `RemoteRoomChoice.id`.
    public var choice: String
    public var text: String?

    public init(roomID: UUID, decisionID: String, choice: String, text: String? = nil) {
        self.roomID = roomID
        self.decisionID = decisionID
        self.choice = choice
        self.text = text
    }
}

/// A room as the phone sees it.
public struct RemoteRoom: Codable, Hashable, Sendable, Identifiable {
    public enum State: String, Codable, Sendable {
        case idle
        case running
        case paused
        case stopped

        public var label: String {
            switch self {
            case .idle: "Idle"
            case .running: "Running"
            case .paused: "Paused"
            case .stopped: "Stopped"
            }
        }
    }

    public var id: UUID
    public var title: String
    public var directory: String
    public var mode: RoomMode
    public var agents: [RemoteAgent]
    public var leadAgentID: UUID?
    public var state: State
    public var permissionMode: PermissionMode
    /// The combined room transcript; open it with `openSession`. Same id as the room's Session Hub row.
    public var sessionID: String
    public var usage: Usage
    public var lastActivity: Date

    // Added after protocol 3 shipped. Older Macs leave them out (they decode as empty), older phones ignore them.

    /// The run's step in the Mac's words ("Waiting for plan approval", "Debating").
    public var phaseLabel: String?
    /// Why the room is paused.
    public var pauseReason: String?
    /// What the room waits on the user for.
    public var decision: RemoteRoomDecision?
    /// Open permission prompts from the room's agents and their subagents, oldest first. Answer them with
    /// `replyPermission` like any other prompt (each carries its own session id).
    public var permissions: [PermissionRequest]
    /// The room's goal (goal mode), while it runs and after it ends (`RemoteSwarm.swift`).
    public var goal: RemoteGoal?
    /// Each agent's role, state, current step and spend, in roster order (`RemoteSwarm.swift`).
    public var members: [RemoteMember]

    public init(id: UUID, title: String, directory: String, mode: RoomMode, agents: [RemoteAgent], leadAgentID: UUID? = nil,
                state: State, permissionMode: PermissionMode, sessionID: String, usage: Usage = .zero, lastActivity: Date = Date(),
                phaseLabel: String? = nil, pauseReason: String? = nil, decision: RemoteRoomDecision? = nil,
                permissions: [PermissionRequest] = [], goal: RemoteGoal? = nil, members: [RemoteMember] = []) {
        self.id = id
        self.title = title
        self.directory = directory
        self.mode = mode
        self.agents = agents
        self.leadAgentID = leadAgentID
        self.state = state
        self.permissionMode = permissionMode
        self.sessionID = sessionID
        self.usage = usage
        self.lastActivity = lastActivity
        self.phaseLabel = phaseLabel
        self.pauseReason = pauseReason
        self.decision = decision
        self.permissions = permissions
        self.goal = goal
        self.members = members
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, directory, mode, agents, leadAgentID, state, permissionMode, sessionID, usage, lastActivity
        case phaseLabel, pauseReason, decision, permissions, goal, members
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        directory = try c.decode(String.self, forKey: .directory)
        mode = try c.decode(RoomMode.self, forKey: .mode)
        agents = try c.decode([RemoteAgent].self, forKey: .agents)
        leadAgentID = try c.decodeIfPresent(UUID.self, forKey: .leadAgentID)
        state = try c.decode(State.self, forKey: .state)
        permissionMode = try c.decode(PermissionMode.self, forKey: .permissionMode)
        sessionID = try c.decode(String.self, forKey: .sessionID)
        usage = try c.decode(Usage.self, forKey: .usage)
        lastActivity = try c.decode(Date.self, forKey: .lastActivity)
        phaseLabel = try c.decodeIfPresent(String.self, forKey: .phaseLabel)
        pauseReason = try c.decodeIfPresent(String.self, forKey: .pauseReason)
        // A decision this phone cannot read is left out rather than losing the whole room.
        decision = (try? c.decodeIfPresent(RemoteRoomDecision.self, forKey: .decision)) ?? nil
        permissions = (try? c.decodeIfPresent([PermissionRequest].self, forKey: .permissions)) ?? []
        goal = (try? c.decodeIfPresent(RemoteGoal.self, forKey: .goal)) ?? nil
        members = (try? c.decodeIfPresent([RemoteMember].self, forKey: .members)) ?? []
    }

    /// True while a run exists that Stop would end.
    public var isRunActive: Bool {
        state == .running || state == .paused || decision?.needsYou == true
    }

    /// Waiting on the user: a decision or a permission prompt.
    public var needsYou: Bool {
        decision?.needsYou == true || !permissions.isEmpty
    }
}

/// Everything the phone needs to show one chat.
public struct RemoteTranscript: Codable, Hashable, Sendable {
    public var sessionID: String
    public var title: String
    public var items: [TranscriptItem]
    public var activity: SessionActivity
    public var permissionMode: PermissionMode?
    /// Set for room transcripts.
    public var roomID: UUID?
    /// Agents that may speak in this chat (names and colours for rows, `@agent` choices for the composer).
    public var agents: [RemoteAgent]
    /// Active model provider id (added after protocol 4 shipped).
    public var modelProviderID: String?
    /// Active model id (added after protocol 4 shipped).
    public var modelID: String?
    /// Staged next-message model display name (added after protocol 4 shipped).
    public var pendingModelName: String?
    /// Inline second opinions on replies in this transcript (added after protocol 4 shipped).
    public var secondOpinions: [RemoteSecondOpinion]
    /// Pictures and files attached to the user's messages, by message row id (added after protocol 4 shipped), and
    /// pictures made with Ensemble's image tool, by the id of the tool row that asked for them. Names and kinds only:
    /// the bytes stay on the Mac, so a chat with many pictures costs the relay nothing extra.
    public var attachments: [String: [MessageAttachment]]

    public init(sessionID: String, title: String, items: [TranscriptItem], activity: SessionActivity = .idle,
                permissionMode: PermissionMode? = nil, roomID: UUID? = nil, agents: [RemoteAgent] = [],
                modelProviderID: String? = nil, modelID: String? = nil, pendingModelName: String? = nil,
                secondOpinions: [RemoteSecondOpinion] = [], attachments: [String: [MessageAttachment]] = [:]) {
        self.sessionID = sessionID
        self.title = title
        self.items = items
        self.activity = activity
        self.permissionMode = permissionMode
        self.roomID = roomID
        self.agents = agents
        self.modelProviderID = modelProviderID
        self.modelID = modelID
        self.pendingModelName = pendingModelName
        self.secondOpinions = secondOpinions
        self.attachments = attachments
    }

    private enum CodingKeys: String, CodingKey {
        case sessionID, title, items, activity, permissionMode, roomID, agents
        case modelProviderID, modelID, pendingModelName, secondOpinions, attachments
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try c.decode(String.self, forKey: .sessionID)
        title = try c.decode(String.self, forKey: .title)
        items = try c.decode([TranscriptItem].self, forKey: .items)
        activity = try c.decode(SessionActivity.self, forKey: .activity)
        permissionMode = try c.decodeIfPresent(PermissionMode.self, forKey: .permissionMode)
        roomID = try c.decodeIfPresent(UUID.self, forKey: .roomID)
        agents = try c.decodeIfPresent([RemoteAgent].self, forKey: .agents) ?? []
        modelProviderID = try c.decodeIfPresent(String.self, forKey: .modelProviderID)
        modelID = try c.decodeIfPresent(String.self, forKey: .modelID)
        pendingModelName = try c.decodeIfPresent(String.self, forKey: .pendingModelName)
        secondOpinions = (try? c.decodeIfPresent([RemoteSecondOpinion].self, forKey: .secondOpinions)) ?? []
        attachments = (try? c.decodeIfPresent([String: [MessageAttachment]].self, forKey: .attachments)) ?? [:]
    }

    /// What a phone gets for a transcript with attachments. The table goes out without the Mac's file paths, for
    /// every row of the transcript that has some: the user's messages, and the tool rows of `generate_image` calls,
    /// whose saved picture hangs on them (`SessionStore.attachGeneratedPicture`). A phone from before tool row
    /// pictures ignores those entries and still shows the tool row. A user message that is only attachments gets a
    /// few plain words as its text ("Picture", "notes.pdf"), so a phone app from before attachments shows those words
    /// instead of an empty bubble. A newer phone draws chips and leaves the words out (`RemoteTranscript.showsText(of:)`).
    public static func remoteRows(_ items: [TranscriptItem], attachments: [String: [MessageAttachment]])
        -> (items: [TranscriptItem], attachments: [String: [MessageAttachment]]) {
        guard !attachments.isEmpty else { return (items, [:]) }
        var table: [String: [MessageAttachment]] = [:]
        let mapped = items.map { item -> TranscriptItem in
            guard let attached = attachments[item.id], !attached.isEmpty else { return item }
            table[item.id] = attached.map(\.forRemote)
            guard case .user(let id, let text, let date) = item, text.isEmpty else { return item }
            return .user(id: id, text: MessageAttachments.summary(attached), date: date)
        }
        return (mapped, table)
    }

    /// False when a user row's text is only the stand-in for its attachments, which the phone draws as chips. Only
    /// user rows get a stand-in.
    public func showsText(of itemID: String, text: String) -> Bool {
        guard let attached = attachments[itemID], !attached.isEmpty else { return true }
        return text != MessageAttachments.summary(attached)
    }
}

/// One available model the phone can pick for sessions, rooms, or second opinions.
public struct RemoteModelOption: Codable, Hashable, Sendable, Identifiable {
    public var providerID: String
    public var modelID: String
    public var name: String
    public var makerName: String
    public var engineLabel: String
    /// Who pays for the model: a `ModelBilling` raw value ("subscription", "apiKey", "free", "local"). Added after
    /// protocol 4 shipped: optional, so a phone decodes a Mac that does not send it, and an older phone skips it.
    public var billing: String?

    public var id: String { "\(providerID)/\(modelID)" }

    public init(providerID: String, modelID: String, name: String, makerName: String, engineLabel: String, billing: String? = nil) {
        self.providerID = providerID
        self.modelID = modelID
        self.name = name
        self.makerName = makerName
        self.engineLabel = engineLabel
        self.billing = billing
    }
}

/// Request from the phone to switch or stage a model in a session.
public struct RemoteChangeModel: Codable, Hashable, Sendable {
    public var sessionID: String
    public var providerID: String
    public var modelID: String

    public init(sessionID: String, providerID: String, modelID: String) {
        self.sessionID = sessionID
        self.providerID = providerID
        self.modelID = modelID
    }
}

/// Request from the phone to create a new solo session.
public struct RemoteCreateSession: Codable, Hashable, Sendable {
    public var directory: String
    public var providerID: String
    public var modelID: String
    public var title: String?

    public init(directory: String, providerID: String, modelID: String, title: String? = nil) {
        self.directory = directory
        self.providerID = providerID
        self.modelID = modelID
        self.title = title
    }
}

/// One agent specification when creating a room from the phone.
public struct RemoteNewRoomAgent: Codable, Hashable, Sendable {
    public var name: String
    public var role: String
    public var providerID: String
    public var modelID: String

    public init(name: String, role: String = "", providerID: String, modelID: String) {
        self.name = name
        self.role = role
        self.providerID = providerID
        self.modelID = modelID
    }
}

/// Request from the phone to create a new multi-agent room.
public struct RemoteCreateRoom: Codable, Hashable, Sendable {
    public var directory: String
    public var title: String
    public var mode: RoomMode
    public var agents: [RemoteNewRoomAgent]

    public init(directory: String, title: String, mode: RoomMode, agents: [RemoteNewRoomAgent]) {
        self.directory = directory
        self.title = title
        self.mode = mode
        self.agents = agents
    }
}

/// One changed file in a session or room working-tree diff.
public struct RemoteDiffFile: Codable, Hashable, Sendable, Identifiable {
    public var path: String
    public var status: String
    public var additions: Int
    public var deletions: Int
    public var diffText: String

    public var id: String { path }

    public init(path: String, status: String, additions: Int, deletions: Int, diffText: String) {
        self.path = path
        self.status = status
        self.additions = additions
        self.deletions = deletions
        self.diffText = diffText
    }
}

/// Working-tree diff for one session or room.
public struct RemoteSessionDiff: Codable, Hashable, Sendable {
    public var sessionID: String
    public var directory: String
    public var files: [RemoteDiffFile]
    public var truncated: Bool

    public init(sessionID: String, directory: String, files: [RemoteDiffFile], truncated: Bool = false) {
        self.sessionID = sessionID
        self.directory = directory
        self.files = files
        self.truncated = truncated
    }

    private enum CodingKeys: String, CodingKey {
        case sessionID, directory, files, truncated
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try c.decode(String.self, forKey: .sessionID)
        directory = try c.decode(String.self, forKey: .directory)
        files = try c.decodeIfPresent([RemoteDiffFile].self, forKey: .files) ?? []
        truncated = try c.decodeIfPresent(Bool.self, forKey: .truncated) ?? false
    }
}

/// What the Mac's details panel shows for one session: where it runs, how full the context is,
/// the files it changed and the connectors (MCP servers).
public struct RemoteSessionDetails: Codable, Hashable, Sendable {
    public var sessionID: String
    public var macName: String
    public var directory: String
    public var extraFolders: [String]
    /// nil when the Mac has no numbers yet.
    public var context: ContextBreakdown?
    /// Changed files, without diff text (`diff` is nil) to keep the message small.
    public var outputs: [FileChange]
    public var connectors: [ConnectorInfo]

    public init(sessionID: String, macName: String, directory: String, extraFolders: [String] = [],
                context: ContextBreakdown? = nil, outputs: [FileChange] = [], connectors: [ConnectorInfo] = []) {
        self.sessionID = sessionID
        self.macName = macName
        self.directory = directory
        self.extraFolders = extraFolders
        self.context = context
        self.outputs = outputs
        self.connectors = connectors
    }

    private enum CodingKeys: String, CodingKey {
        case sessionID, macName, directory, extraFolders, context, outputs, connectors
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try c.decode(String.self, forKey: .sessionID)
        macName = try c.decodeIfPresent(String.self, forKey: .macName) ?? ""
        directory = try c.decodeIfPresent(String.self, forKey: .directory) ?? ""
        extraFolders = try c.decodeIfPresent([String].self, forKey: .extraFolders) ?? []
        context = try c.decodeIfPresent(ContextBreakdown.self, forKey: .context)
        outputs = try c.decodeIfPresent([FileChange].self, forKey: .outputs) ?? []
        connectors = try c.decodeIfPresent([ConnectorInfo].self, forKey: .connectors) ?? []
    }
}

/// An inline second-opinion critique attached to an assistant reply.
public struct RemoteSecondOpinion: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var itemID: String
    public var modelName: String
    public var makerName: String
    /// `"running"`, `"ready"`, or `"failed"`.
    public var status: String
    public var verdict: String?
    public var summary: String?
    public var concerns: [String]
    public var details: String?
    public var error: String?
    /// Who asked for it: `"secondOpinion"` (the user pressed Second opinion) or `"turnReview"` (task routing's
    /// "Review each turn"). Added after protocol 3 shipped: older Macs send none, which means a second opinion, and
    /// older phones ignore it.
    public var kind: String?

    public static let secondOpinionKind = "secondOpinion"
    public static let turnReviewKind = "turnReview"

    public init(id: UUID = UUID(), itemID: String, modelName: String, makerName: String, status: String,
                verdict: String? = nil, summary: String? = nil, concerns: [String] = [],
                details: String? = nil, error: String? = nil, kind: String? = nil) {
        self.id = id
        self.itemID = itemID
        self.modelName = modelName
        self.makerName = makerName
        self.status = status
        self.verdict = verdict
        self.summary = summary
        self.concerns = concerns
        self.details = details
        self.error = error
        self.kind = kind
    }

    public var isTurnReview: Bool { kind == Self.turnReviewKind }

    /// The card's title, the same as on the Mac (`SecondOpinion.Kind.title`).
    public var title: String { isTurnReview ? "Review of this turn" : "Second opinion" }

    /// The card's line while the model works, the same as on the Mac (`SecondOpinion.Kind.workingLine`).
    public var workingLine: String {
        isTurnReview ? "\(modelName) is reviewing the changes of this turn" : "Getting a second opinion from \(modelName)"
    }

    /// The card's line when it failed without a reason.
    public var failedLine: String { isTurnReview ? "The review of this turn failed." : "Second opinion failed." }

    private enum CodingKeys: String, CodingKey {
        case id, itemID, modelName, makerName, status, verdict, summary, concerns, details, error, kind
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        itemID = try c.decode(String.self, forKey: .itemID)
        modelName = try c.decode(String.self, forKey: .modelName)
        makerName = try c.decodeIfPresent(String.self, forKey: .makerName) ?? ""
        status = try c.decode(String.self, forKey: .status)
        verdict = try c.decodeIfPresent(String.self, forKey: .verdict)
        summary = try c.decodeIfPresent(String.self, forKey: .summary)
        concerns = try c.decodeIfPresent([String].self, forKey: .concerns) ?? []
        details = try c.decodeIfPresent(String.self, forKey: .details)
        error = try c.decodeIfPresent(String.self, forKey: .error)
        kind = try c.decodeIfPresent(String.self, forKey: .kind)
    }
}

/// Request from the phone to ask another model for a second opinion on a reply.
public struct RemoteSecondOpinionRequest: Codable, Hashable, Sendable {
    public var sessionID: String
    public var itemID: String
    public var replyText: String
    public var providerID: String
    public var modelID: String

    public init(sessionID: String, itemID: String, replyText: String, providerID: String, modelID: String) {
        self.sessionID = sessionID
        self.itemID = itemID
        self.replyText = replyText
        self.providerID = providerID
        self.modelID = modelID
    }
}

/// Usage and spending for the phone's Usage screen.
public struct RemoteUsageSummary: Codable, Hashable, Sendable {
    public struct Row: Codable, Hashable, Sendable, Identifiable {
        public var id: String
        public var label: String
        public var usage: Usage
        public var capUSD: Double?
        public var colorHex: String?

        public init(id: String, label: String, usage: Usage, capUSD: Double? = nil, colorHex: String? = nil) {
            self.id = id
            self.label = label
            self.usage = usage
            self.capUSD = capUSD
            self.colorHex = colorHex
        }
    }

    public var today: Usage
    public var week: Usage
    public var providers: [Row]
    public var agents: [Row]
    public var updated: Date
    /// Subscription plan limits (Claude plan, Google AI plan). Added after protocol 3 shipped: older Macs send none.
    public var plans: [RemotePlanUsage]?

    public init(today: Usage = .zero, week: Usage = .zero, providers: [Row] = [], agents: [Row] = [], updated: Date = Date(),
                plans: [RemotePlanUsage]? = nil) {
        self.today = today
        self.week = week
        self.providers = providers
        self.agents = agents
        self.updated = updated
        self.plans = plans
    }
}

/// One subscription's plan limits for the phone's Usage screen.
public struct RemotePlanUsage: Codable, Hashable, Sendable, Identifiable {
    public struct Window: Codable, Hashable, Sendable, Identifiable {
        public var id: String
        /// The model group the limit covers ("Gemini models"); nil for plans with one group.
        public var group: String?
        /// "Five-hour limit", "Weekly limit".
        public var label: String
        /// 0...1.
        public var usedFraction: Double
        public var resetsAt: Date?

        public init(id: String, group: String? = nil, label: String, usedFraction: Double, resetsAt: Date? = nil) {
            self.id = id
            self.group = group
            self.label = label
            self.usedFraction = usedFraction
            self.resetsAt = resetsAt
        }
    }

    /// `claude`, `googleAI` (`SubscriptionPlan`).
    public var id: String
    /// "Claude plan", "Google AI plan".
    public var title: String
    public var windows: [Window]
    public var limitReached: Bool
    /// When a reached limit resets, if reported.
    public var resetsAt: Date?
    /// Shown when there are no bars: "agy does not report how much of the plan is left".
    public var note: String?

    public init(id: String, title: String, windows: [Window] = [], limitReached: Bool = false, resetsAt: Date? = nil, note: String? = nil) {
        self.id = id
        self.title = title
        self.windows = windows
        self.limitReached = limitReached
        self.resetsAt = resetsAt
        self.note = note
    }
}

/// Answers to an agent's questions (`PermissionRequest.questions`) from the phone. Empty `answers` declines.
/// Added after protocol 3 shipped: a Mac without it answers `unknownMessage`, and nothing older changes.
public struct RemoteQuestionAnswer: Codable, Hashable, Sendable {
    public var sessionID: String
    public var requestID: String
    public var answers: [AgentQuestionAnswer]

    public init(sessionID: String, requestID: String, answers: [AgentQuestionAnswer]) {
        self.sessionID = sessionID
        self.requestID = requestID
        self.answers = answers
    }
}

/// Proceed or Keep planning on a plan (`PermissionRequest.plan`) from the phone. The phone offers only the modes the
/// plan names (`PlanProposal.allowedProceedModes`) and keeps planning without line comments; the Mac checks both.
public struct RemotePlanResponse: Codable, Hashable, Sendable {
    public var sessionID: String
    public var requestID: String
    public var decision: PlanDecision

    public init(sessionID: String, requestID: String, decision: PlanDecision) {
        self.sessionID = sessionID
        self.requestID = requestID
        self.decision = decision
    }
}

/// The Session Hub as the phone needs it: every row plus the open permission prompts, so rows can offer
/// Allow and Reject without opening the chat. Plans and questions are in `permissions` too (with `plan` or
/// `questions` set); phones that predate them see them as ordinary prompts, and the Mac refuses Allow for them.
public struct RemoteHubSnapshot: Codable, Hashable, Sendable {
    public var sessions: [SessionSummary]
    public var permissions: [PermissionRequest]
    /// Models the Mac can currently run (added after protocol 4 shipped).
    public var availableModels: [RemoteModelOption]
    /// Recent project directories (added after protocol 4 shipped).
    public var recentFolders: [String]

    public init(sessions: [SessionSummary], permissions: [PermissionRequest] = [],
                availableModels: [RemoteModelOption] = [], recentFolders: [String] = []) {
        self.sessions = sessions
        self.permissions = permissions
        self.availableModels = availableModels
        self.recentFolders = recentFolders
    }

    private enum CodingKeys: String, CodingKey {
        case sessions, permissions, availableModels, recentFolders
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessions = try c.decode([SessionSummary].self, forKey: .sessions)
        permissions = try c.decodeIfPresent([PermissionRequest].self, forKey: .permissions) ?? []
        availableModels = (try? c.decodeIfPresent([RemoteModelOption].self, forKey: .availableModels)) ?? []
        recentFolders = try c.decodeIfPresent([String].self, forKey: .recentFolders) ?? []
    }
}

/// A live change pushed from the Mac. Codable twin of the engine events the phone cares about.
public enum RemoteUpdate: Codable, Hashable, Sendable {
    /// A Session Hub row appeared or changed.
    case sessionUpserted(session: SessionSummary)
    case sessionRemoved(sessionID: String)
    /// A transcript row appeared or changed. Sent only to phones that have the session open.
    case transcriptUpsert(sessionID: String, item: TranscriptItem)
    /// Streaming text appended to an `agentText` or `reasoning` row. Sent only to phones that have the session open.
    case textDelta(sessionID: String, itemID: String, delta: String)
    case activity(sessionID: String, activity: SessionActivity)
    case permissionAsked(request: PermissionRequest)
    case permissionReplied(sessionID: String, requestID: String, decision: PermissionDecision?)
    case permissionModeChanged(target: RemoteTarget, mode: PermissionMode)
    case usage(sessionID: String, usage: Usage)
    case roomUpserted(room: RemoteRoom)
    case roomRemoved(roomID: UUID)
    case usageSummary(summary: RemoteUsageSummary)
    /// Full hub snapshot update (added after protocol 4 shipped).
    case hubUpdated(hub: RemoteHubSnapshot)
    /// Full transcript snapshot update (added after protocol 4 shipped). Sent only to phones with the session open.
    case transcriptUpdated(transcript: RemoteTranscript)
    /// Empty session replaced during a cross-engine model restart (added after protocol 4 shipped).
    case sessionReplaced(oldSessionID: String, newSession: SessionSummary)

    /// The session whose transcript this update changes, for updates that only phones with the chat open need.
    public var transcriptSessionID: String? {
        switch self {
        case .transcriptUpsert(let id, _), .textDelta(let id, _, _): id
        case .transcriptUpdated(let t): t.sessionID
        default: nil
        }
    }
}

/// Why the Mac refused a request.
public enum RemoteErrorCode: String, Codable, Sendable {
    /// Wrong or missing token. The phone must pair again.
    case unauthorized
    /// The phone's protocol is too old or too new for this Mac.
    case unsupportedVersion
    /// Too many failed pairing attempts from this address.
    case rateLimited
    /// The message could not be read.
    case badRequest
    /// The message type is not known to this Mac.
    case unknownMessage
    case notFound
    /// The Mac tried and the action failed.
    case failed
    /// The Mac is not accepting more phones.
    case busy
    /// The host could not prove it knows the pairing token, so the phone refused it. Never sent by a Mac.
    case macNotVerified
    /// The Mac is not signed in to its relay mailbox.
    case macOffline
    /// The relay's daily budget for this mailbox is spent.
    case limit
}

public struct RemoteError: Codable, Hashable, Sendable, Error, LocalizedError {
    public typealias Code = RemoteErrorCode
    public var code: RemoteErrorCode
    public var message: String

    public init(_ code: RemoteErrorCode, _ message: String) {
        self.code = code
        self.message = message
    }

    public var errorDescription: String? { message }
}
