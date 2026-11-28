import SwiftUI

/// Window menu item that shows the pairing code in Settings > Remote, inside the main window. A closed main window is
/// opened first; it then picks up the request (`RemotePairingRequest.asked`).
struct PairIPhoneButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Pair iPhone…") {
            openWindow(id: "main")
            RemotePairingRequest.show()
        }
        .keyboardShortcut("p", modifiers: [.command, .shift, .option])
    }
}
