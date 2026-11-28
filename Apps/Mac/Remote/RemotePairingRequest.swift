import SwiftUI

/// Window > Pair iPhone and the command palette's Pair iPhone: the window opens Settings > Remote with the pairing code
/// shown, in place of a window of its own. `asked` stays set until a main window opens and consumes it, so choosing
/// Pair iPhone after closing the main window still works once the window reopens.
@MainActor
@Observable
final class RemotePairingRequest {
    static let shared = RemotePairingRequest()

    /// Set by `show()` until a main window picks it up and switches to Settings > Remote.
    var asked = false
    /// Set until the Remote settings page shows the code.
    var pending = false

    /// Asks the main window to show the pairing code.
    static func show() {
        shared.asked = true
        NotificationCenter.default.post(name: .ensembleShowIPhonePairing, object: nil)
    }
}

extension Notification.Name {
    /// Show Settings > Remote with the pairing code (Window > Pair iPhone).
    static let ensembleShowIPhonePairing = Notification.Name("ensemble.showIPhonePairing")
}
