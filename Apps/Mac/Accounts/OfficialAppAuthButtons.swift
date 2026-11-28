import SwiftUI
import EnsembleKit

/// Sign in and Sign out on an official app's row (Claude, Google AI). Each runs the app's own command
/// (`OfficialAppAuthCommand`); Sign out asks first, in the app's own question popover. While a command runs its
/// button shows progress and is disabled, and a sign-in waiting for the browser can be cancelled.
struct OfficialAppAuthButtons: View {
    @Environment(\.theme) private var theme
    let run: OfficialAppRun
    /// The sign-out question; nil when the app is not signed in or has no sign-out command.
    var signOut: AppQuestion?
    /// The command Sign out runs, shown in its question.
    var signOutCommand: String?
    /// "Sign in", "Sign in again" or "Switch account"; nil when there is nothing to sign in to.
    var signInTitle: String?
    let onSignIn: () -> Void
    let onCancel: () -> Void
    let onOpenPage: (URL) -> Void
    @State private var question: AppQuestion?

    var body: some View {
        HStack(spacing: theme.z(8)) {
            switch run.running {
            case .signOut:
                progress("Signing out")
            case .signIn:
                if let page = run.signInPage {
                    Button("Open sign-in page") { onOpenPage(page) }
                        .buttonStyle(SecondaryButtonStyle())
                        .help(page.absoluteString)
                }
                Button("Cancel sign-in", action: onCancel)
                    .buttonStyle(SecondaryButtonStyle())
                progress("Signing in")
            case nil:
                if let signOut {
                    Button("Sign out") { question = signOut }
                        .buttonStyle(SecondaryButtonStyle(foreground: theme.danger))
                        .questionPopover($question, width: 300) { _ in
                            if let signOutCommand { CommandLineBox(command: signOutCommand) }
                        }
                }
                if let signInTitle {
                    if signOut == nil, signInTitle == "Sign in" {
                        Button(signInTitle, action: onSignIn).buttonStyle(PrimaryButtonStyle())
                    } else {
                        Button(signInTitle, action: onSignIn).buttonStyle(SecondaryButtonStyle())
                    }
                }
            }
        }
    }

    /// The running command's button: a spinner and what it is doing, disabled.
    private func progress(_ title: String) -> some View {
        Button {} label: {
            HStack(spacing: theme.z(6)) {
                Spinner(size: 10, lineWidth: 1.4)
                Text(title)
            }
        }
        .buttonStyle(SecondaryButtonStyle())
        .disabled(true)
    }
}

/// A command in a small code box, selectable so it can be checked or copied.
struct CommandLineBox: View {
    let command: String
    @Environment(\.theme) private var theme

    var body: some View {
        Text(command)
            .font(theme.font(size: 11.5, design: .monospaced))
            .foregroundStyle(theme.inlineCodeText)
            .selectableText()
            .padding(.horizontal, theme.z(8))
            .padding(.vertical, theme.z(6))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: theme.z(6), style: .continuous).fill(theme.codeBackground))
    }
}

extension OfficialAppRun {
    /// The line under a row while its sign-in waits for the person.
    var waitingText: String? {
        running == .signIn ? "Finish signing in in your browser. This row updates when the command ends." : nil
    }
}
