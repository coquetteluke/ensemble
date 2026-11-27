import SwiftUI

/// Window menu item that shows the pairing code in Settings > Remote, inside the main window.
struct PairIPhoneButton: View {
    var body: some View {
        Button("Pair iPhone…") { RemotePairingRequest.show() }
            .keyboardShortcut("p", modifiers: [.command, .shift, .option])
    }
}
