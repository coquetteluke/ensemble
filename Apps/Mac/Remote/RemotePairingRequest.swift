import SwiftUI

/// Window > Pair iPhone and the command palette's Pair iPhone: the window opens Settings > Remote with the pairing code
/// shown, in place of a window of its own. Post `.ensembleShowIPhonePairing`; the main window does the rest.
@MainActor
@Observable
final class RemotePairingRequest {
    static let shared = RemotePairingRequest()

    /// Set until the Remote settings page shows the code.
    var pending = false

    /// Asks the main window to show the pairing code.
    static func show() {
        NotificationCenter.default.post(name: .ensembleShowIPhonePairing, object: nil)
    }
}

extension Notification.Name {
    /// Show Settings > Remote with the pairing code (Window > Pair iPhone).
    static let ensembleShowIPhonePairing = Notification.Name("ensemble.showIPhonePairing")
}
