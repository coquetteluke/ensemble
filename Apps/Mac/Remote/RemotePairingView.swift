import EnsembleKit
import SwiftUI

/// Shared wording and status dot colours for `RelayHostStatus` in Settings and the pairing sheet.
enum RemoteRelayStatusDisplay {
    static func text(for status: RelayHostStatus) -> String {
        switch status {
        case .off:
            "Off"
        case .connecting:
            "Connecting to the relay"
        case .connected:
            "Connected through the relay"
        case .unreachable:
            "Relay unreachable"
        case .limitReached(let resetsAt):
            if let resetsAt {
                "Daily relay limit reached, resets at \(resetsAt.formatted(date: .omitted, time: .shortened))"
            } else {
                "Daily relay limit reached"
            }
        case .mailboxTaken:
            "This relay address is in use by another Mac"
        }
    }

    static func color(for status: RelayHostStatus, theme: Theme) -> Color {
        switch status {
        case .off, .connecting:
            theme.textTertiary.opacity(0.6)
        case .connected:
            theme.success
        case .unreachable, .limitReached:
            theme.warning
        case .mailboxTaken:
            theme.danger
        }
    }

    static func help(for status: RelayHostStatus) -> String {
        if case .unreachable(let reason) = status { return reason }
        return ""
    }
}

/// The pairing sheet: QR code for the iPhone, the addresses it will try, Regenerate code, connected phones.
struct RemotePairingView: View {
    @Bindable var controller: RemoteControlController
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme
    @Environment(\.isSnapshot) private var isSnapshot
    @State private var confirmRegenerate: Bool

    /// `confirmingRegenerate` is for snapshots; the app passes nothing.
    init(controller: RemoteControlController, confirmingRegenerate: Bool = false) {
        self.controller = controller
        _confirmRegenerate = State(initialValue: confirmingRegenerate)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.z(18)) {
            HStack {
                Text("Pair your iPhone")
                    .font(theme.font(size: 18, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
                Spacer()
                Toggle("Remote Control", isOn: Binding(
                    get: { controller.isOn },
                    set: { on in Task { await controller.setEnabled(on) } }))
                    .toggleStyle(CompactSwitchStyle())
                    .foregroundStyle(theme.textSecondary)
                    .fixedSize()
            }

            if controller.needsRescanNotice {
                HStack(spacing: theme.z(8)) {
                    Image(systemName: "qrcode")
                        .foregroundStyle(theme.warning)
                    Text("Scan the new pairing code")
                        .font(theme.font(size: 13, weight: .medium))
                        .foregroundStyle(theme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Dismiss") { controller.dismissRescanNotice() }
                        .buttonStyle(SecondaryButtonStyle())
                }
                .padding(.horizontal, theme.z(12))
                .padding(.vertical, theme.z(8))
                .background(theme.warning.opacity(0.12), in: RoundedRectangle(cornerRadius: theme.z(8), style: .continuous))
            }

            HStack(alignment: .top, spacing: theme.z(24)) {
                qrPanel
                VStack(alignment: .leading, spacing: theme.z(14)) {
                    steps
                    hostList
                    statusLine
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            devicesSection

            if confirmRegenerate {
                regenerateConfirmation
            } else {
                HStack(spacing: theme.z(8)) {
                    Button("Copy pairing code") { controller.copyPairingCode() }
                        .buttonStyle(SecondaryButtonStyle())
                        .disabled(controller.pairing == nil)
                        .help("Copies the code as text, for pasting into the iPhone app instead of scanning.")
                    Button("Regenerate code") { confirmRegenerate = true }
                        .buttonStyle(SecondaryButtonStyle())
                    Spacer()
                    Button("Done") { dismiss() }
                        .buttonStyle(PrimaryButtonStyle())
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .font(theme.font(size: 13))
        .padding(theme.z(24))
        .frame(width: theme.z(620))
        .background(theme.background)
        .onAppear {
            if controller.pairing == nil { controller.rebuildPairing() }
        }
        .task {
            guard !isSnapshot else { return }
            await controller.refreshNetwork()
        }
    }

    /// Takes the place of the buttons while the person decides: what regenerating does, Cancel and Regenerate.
    private var regenerateConfirmation: some View {
        HStack(spacing: theme.z(8)) {
            VStack(alignment: .leading, spacing: theme.z(2)) {
                Text("Regenerate the pairing code?")
                    .font(theme.font(size: 13, weight: .medium))
                    .foregroundStyle(theme.textPrimary)
                Text("Every paired iPhone is disconnected and must scan the new code.")
                    .font(theme.font(size: 12))
                    .foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: theme.z(8))
            Button("Cancel") { confirmRegenerate = false }
                .buttonStyle(SecondaryButtonStyle())
                .help("Keep the code (Escape)")
            Button("Regenerate", action: regenerate)
                .buttonStyle(SecondaryButtonStyle(foreground: theme.danger))
                .help("Make a new code (Return)")
        }
        .padding(.horizontal, theme.z(12))
        .padding(.vertical, theme.z(8))
        .background(theme.danger.opacity(0.10), in: RoundedRectangle(cornerRadius: theme.z(8), style: .continuous))
        // Escape backs out of the question only, never out of the page or into Session > Stop; Return regenerates
        // unless a text field has the keyboard.
        .background(EscapeKeyMonitor(isActive: !isSnapshot, onEscape: { confirmRegenerate = false }, onKey: { key in
            guard QuestionKeys.answer(for: key, typing: WindowQuestionBanner.isTyping) == .confirm else { return false }
            regenerate()
            return true
        }))
    }

    private func regenerate() {
        confirmRegenerate = false
        Task { await controller.regenerateCode() }
    }

    private var qrPanel: some View {
        ZStack {
            RoundedRectangle(cornerRadius: theme.z(14), style: .continuous)
                .fill(.white)
                .overlay(
                    RoundedRectangle(cornerRadius: theme.z(14), style: .continuous)
                        .strokeBorder(theme.border, lineWidth: 1)
                )
            if let image = controller.qrImage {
                Image(decorative: image, scale: 1)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .padding(theme.z(14))
                    .accessibilityLabel("Pairing QR code")
            } else {
                VStack(spacing: theme.z(8)) {
                    Image(systemName: "network.slash")
                        .font(theme.font(size: 28))
                    Text(noCodeReason)
                        .font(theme.font(size: 12.5))
                        .multilineTextAlignment(.center)
                }
                .foregroundStyle(.black.opacity(0.65))
                .padding(theme.z(14))
            }
        }
        .frame(width: theme.z(224), height: theme.z(224))
    }

    private var noCodeReason: String {
        if let error = controller.tokenError { return error }
        return "Turn on Connect from anywhere or start Tailscale on this Mac to pair."
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: theme.z(6)) {
            Text("1. Install Ensemble on your iPhone and open it.")
            Text("2. Tap Scan pairing code and point it at this code.")
            if controller.relayEnabled {
                Text("3. Keep Remote Control on so your iPhone can connect from anywhere.")
            } else {
                Text("3. Keep Tailscale on on both devices to connect from anywhere.")
            }
        }
        .font(theme.font(size: 13))
        .foregroundStyle(theme.textSecondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var hostList: some View {
        let hosts = controller.pairing?.hosts ?? []
        let relay = controller.pairing?.relay
        return VStack(alignment: .leading, spacing: theme.z(4)) {
            Text("Addresses the iPhone tries, in order")
                .font(theme.font(size: 11.5, weight: .semibold))
                .foregroundStyle(theme.textSecondary)
            if hosts.isEmpty && relay == nil {
                Text("None yet")
                    .font(theme.font(size: 13))
                    .foregroundStyle(theme.textTertiary)
            } else {
                ForEach(hosts, id: \.self) { host in
                    Text("\(host):\(String(controller.port))")
                        .font(theme.font(size: 12.5, design: .monospaced))
                        .textSelection(.enabled)
                }
                if let relay {
                    Text("Relay (\(Self.relayDisplayHost(relay.url)))")
                        .font(theme.font(size: 12.5, design: .monospaced))
                        .textSelection(.enabled)
                }
            }
        }
    }

    private static func relayDisplayHost(_ rawURL: String) -> String {
        guard let url = URL(string: rawURL), let host = url.host(percentEncoded: false), !host.isEmpty else {
            return rawURL
        }
        if let port = url.port {
            return "\(host):\(port)"
        }
        return host
    }

    @ViewBuilder
    private var statusLine: some View {
        switch controller.phase {
        case .off:
            Label("Remote Control is off. Turn it on so the iPhone can connect.", systemImage: "pause.circle")
                .font(theme.font(size: 12.5))
                .foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        case .starting:
            Label("Starting", systemImage: "hourglass")
                .font(theme.font(size: 12.5))
                .foregroundStyle(theme.textSecondary)
        case .on:
            VStack(alignment: .leading, spacing: theme.z(4)) {
                if !controller.status.listening.isEmpty {
                    Label("Listening on \(controller.status.listening.joined(separator: ", "))",
                          systemImage: "dot.radiowaves.left.and.right")
                        .font(theme.font(size: 12.5))
                        .foregroundStyle(theme.success)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if controller.relayEnabled {
                    HStack(spacing: theme.z(6)) {
                        StatusDot(RemoteRelayStatusDisplay.color(for: controller.relayStatus, theme: theme))
                        Text(RemoteRelayStatusDisplay.text(for: controller.relayStatus))
                            .font(theme.font(size: 12.5))
                            .foregroundStyle(theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                ForEach(controller.status.failedAddresses.sorted(by: { $0.key < $1.key }), id: \.key) { address, reason in
                    Text("\(address): \(reason)")
                        .font(theme.font(size: 11.5))
                        .foregroundStyle(theme.warning)
                }
            }
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(theme.font(size: 12.5))
                .foregroundStyle(theme.danger)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var devicesSection: some View {
        VStack(alignment: .leading, spacing: theme.z(6)) {
            Text("Connected iPhones")
                .font(theme.font(size: 11.5, weight: .semibold))
                .foregroundStyle(theme.textSecondary)
            if controller.devices.isEmpty {
                Text("None")
                    .font(theme.font(size: 13))
                    .foregroundStyle(theme.textTertiary)
            } else {
                ForEach(controller.devices) { device in
                    HStack(spacing: theme.z(8)) {
                        Image(systemName: "iphone")
                        Text(device.name.isEmpty ? "iPhone" : device.name)
                        Text(device.address.hasPrefix("relay:") ? "via relay" : device.address)
                            .font(theme.font(size: 11.5, design: .monospaced))
                            .foregroundStyle(theme.textSecondary)
                        Spacer()
                        Text("since \(device.connectedAt.formatted(date: .omitted, time: .shortened))")
                            .font(theme.font(size: 11.5))
                            .foregroundStyle(theme.textSecondary)
                    }
                    .font(theme.font(size: 13))
                }
            }
        }
        .padding(theme.z(12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: theme.z(10), style: .continuous).fill(theme.elevated))
        .overlay(RoundedRectangle(cornerRadius: theme.z(10), style: .continuous).strokeBorder(theme.border, lineWidth: 1))
    }
}

/// Remote Control settings: the toggle, cloud relay, direct connection options and the pairing sheet.
struct RemoteControlSettingsView: View {
    @Bindable var controller: RemoteControlController
    @Environment(\.theme) private var theme
    @State private var showPairing = false
    @State private var portText: String
    @State private var portError: String?
    @State private var advancedExpanded: Bool
    @State private var relayAddressText: String
    @State private var relayAddressError: String?

    /// The `initial...` values are for snapshots; the app passes only the controller.
    init(controller: RemoteControlController,
         advancedInitiallyExpanded: Bool = false,
         initialRelayAddressText: String? = nil,
         initialRelayAddressError: String? = nil,
         initialPortText: String? = nil,
         initialPortError: String? = nil) {
        self.controller = controller
        _portText = State(initialValue: initialPortText ?? String(controller.port))
        _portError = State(initialValue: initialPortError)
        _advancedExpanded = State(initialValue: advancedInitiallyExpanded)
        _relayAddressText = State(initialValue: initialRelayAddressText ?? controller.relayURL)
        _relayAddressError = State(initialValue: initialRelayAddressError)
    }

    private var relayAddressEdited: Bool {
        relayAddressText.trimmingCharacters(in: .whitespacesAndNewlines) != controller.relayURL
    }

    private var portEdited: Bool {
        portText.trimmingCharacters(in: .whitespacesAndNewlines) != String(controller.port)
    }

    var body: some View {
        Form {
            Section {
                Toggle("Remote Control", isOn: Binding(
                    get: { controller.isOn },
                    set: { on in Task { await controller.setEnabled(on) } }))
                LabeledContent("Pair an iPhone") {
                    Button("Show pairing code") { showPairing = true }
                }
                if controller.needsRescanNotice {
                    HStack(spacing: theme.z(8)) {
                        Image(systemName: "qrcode")
                            .foregroundStyle(theme.warning)
                        Text("Scan the new pairing code")
                            .foregroundStyle(theme.warning)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Dismiss") { controller.dismissRescanNotice() }
                    }
                }
            } footer: {
                Text("Lets Ensemble on your iPhone watch and steer this Mac. Only paired phones can connect.")
            }

            Section {
                Toggle("Connect from anywhere (end-to-end encrypted)", isOn: Binding(
                    get: { controller.relayEnabled },
                    set: { on in Task { await controller.setRelayEnabled(on) } }))
                if controller.relayEnabled {
                    LabeledContent("Status") {
                        HStack(spacing: theme.z(6)) {
                            StatusDot(RemoteRelayStatusDisplay.color(for: controller.relayStatus, theme: theme))
                            Text(RemoteRelayStatusDisplay.text(for: controller.relayStatus))
                                .multilineTextAlignment(.trailing)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .help(RemoteRelayStatusDisplay.help(for: controller.relayStatus))
                    }
                }
                SettingsDisclosureRow(title: "Relay address", isExpanded: $advancedExpanded,
                                      summary: controller.relayURL == RelayDefaults.url ? "Default" : "Custom")
                if advancedExpanded {
                    VStack(alignment: .leading, spacing: theme.z(6)) {
                        HStack(spacing: theme.z(8)) {
                            InputField(RelayDefaults.url, text: $relayAddressText, monospaced: true)
                                .onSubmit { applyRelayAddress() }
                                .accessibilityLabel("Relay address")
                            if relayAddressEdited {
                                Button("Save") { applyRelayAddress() }
                            } else if controller.relayURL != RelayDefaults.url {
                                Button("Use default") { resetRelayAddress() }
                            }
                        }
                        if let relayAddressError {
                            fieldError(relayAddressError)
                        }
                    }
                }
            } header: {
                Text("Relay")
            }

            Section {
                LabeledContent("Status", value: statusText)
                LabeledContent("Connected iPhones", value: "\(controller.devices.count)")
                VStack(alignment: .leading, spacing: theme.z(6)) {
                    LabeledContent("Port") {
                        HStack(spacing: theme.z(8)) {
                            if portEdited {
                                Button("Save") { applyPort() }
                            }
                            InputField(String(remoteDefaultPort), text: $portText, monospaced: true)
                                .frame(width: theme.z(84))
                                .onSubmit { applyPort() }
                                .accessibilityLabel("Port")
                        }
                    }
                    if let portError {
                        fieldError(portError)
                    }
                }
                Toggle("Also listen on the local network", isOn: Binding(
                    get: { controller.allowLocalNetwork },
                    set: { allow in Task { await controller.setAllowLocalNetwork(allow) } }))
            } header: {
                Text("Direct connection")
            } footer: {
                Text("Phones paired before a port change must scan the new code.")
                Text("Listening on the local network is off by default: direct connections then only come in on this Mac and over Tailscale.")
            }
        }
        .settingsControls()
        .zoomedForm()
        .onChange(of: controller.port) {
            portText = String(controller.port)
            portError = nil
        }
        .onChange(of: controller.relayURL) {
            relayAddressText = controller.relayURL
        }
        .onChange(of: relayAddressText) {
            if !relayAddressEdited {
                relayAddressError = nil
            }
        }
        .onChange(of: portText) {
            // The rule goes away once what is typed follows it, not only when the saved port is typed back.
            if !portEdited || RemotePort.parse(portText) != nil {
                portError = nil
            }
        }
        .sheet(isPresented: $showPairing) {
            RemotePairingView(controller: controller)
                .ensembleTheme()
        }
    }

    /// A problem with what was typed in the field above it.
    private func fieldError(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: theme.z(6)) {
            Image(systemName: "exclamationmark.triangle.fill")
            Text(message)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(theme.font(size: 11.5))
        .foregroundStyle(theme.danger)
        .accessibilityElement(children: .combine)
    }

    private var statusText: String {
        switch controller.phase {
        case .off: "Off"
        case .starting: "Starting"
        case .on:
            switch controller.status.listening.count {
            case 0: "On"
            case 1: "On, 1 address"
            case let count: "On, \(count) addresses"
            }
        case .failed(let message): message
        }
    }

    private func applyRelayAddress() {
        let candidate = relayAddressText
        Task {
            if let error = await controller.setRelayURL(candidate) {
                relayAddressError = error
            } else {
                relayAddressError = nil
                relayAddressText = controller.relayURL
            }
        }
    }

    private func resetRelayAddress() {
        Task {
            relayAddressError = await controller.setRelayURL(RelayDefaults.url)
            relayAddressText = controller.relayURL
        }
    }

    private func applyPort() {
        guard let value = RemotePort.parse(portText) else {
            // The typed text stays in the field so it can be corrected; it used to snap back without a word.
            portError = RemotePort.rule
            return
        }
        portError = nil
        portText = String(value)
        Task { await controller.setPort(value) }
    }
}

/// A settings row that shows or hides the rows under it: the title, what is set now, and a chevron that turns.
struct SettingsDisclosureRow: View {
    let title: String
    @Binding var isExpanded: Bool
    /// What is set now, shown while the rows under it are hidden.
    var summary: String?
    @Environment(\.theme) private var theme
    @Environment(\.isSnapshot) private var isSnapshot
    @State private var hovering = false

    var body: some View {
        Button {
            if isSnapshot {
                isExpanded.toggle()
            } else {
                withAnimation(.easeOut(duration: 0.15)) { isExpanded.toggle() }
            }
        } label: {
            HStack(spacing: theme.z(8)) {
                Text(title)
                    .foregroundStyle(theme.textPrimary)
                Spacer(minLength: theme.z(12))
                if let summary, !isExpanded {
                    Text(summary)
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                }
                Image(systemName: "chevron.right")
                    .font(theme.font(size: 10, weight: .semibold))
                    .foregroundStyle(hovering ? theme.textPrimary : theme.textTertiary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: theme.z(14), height: theme.z(14))
            }
            .frame(maxWidth: .infinity, minHeight: theme.z(28))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(title)
        .accessibilityValue(isExpanded ? "Shown" : "Hidden")
    }
}

#Preview("Pairing") {
    RemotePairingView(controller: .snapshot())
        .ensembleTheme()
}

#Preview("Settings") {
    RemoteControlSettingsView(controller: .snapshot())
        .ensembleTheme()
        .frame(width: 560, height: 620)
}
