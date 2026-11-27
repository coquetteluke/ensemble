import SwiftUI
import EnsembleKit

/// For a button that draws its own filled shape (the round send button, the jump-to-newest circle, a tinted pill):
/// the whole label changes shade a little under the pointer and dims while pressed, the way `PrimaryButtonStyle`
/// treats its own fill. A disabled button does not react and is dimmed, the way the plain style these buttons had
/// before dims a disabled label, so an empty send button does not read as ready to press.
struct FilledHoverButtonStyle: ButtonStyle {
    /// What the label is filled with, which decides the direction of the change.
    enum Fill {
        /// The accent colour: brightens, like `PrimaryButtonStyle`.
        case accent
        /// A surface colour or a faint tint: brightens in dark mode and darkens in light mode, where a surface is
        /// already close to white.
        case surface
    }

    var fill: Fill = .surface

    func makeBody(configuration: Configuration) -> some View {
        StyledLabel(configuration: configuration, fill: fill)
    }

    private struct StyledLabel: View {
        let configuration: Configuration
        let fill: Fill
        @Environment(\.theme) private var theme
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        /// What the plain button style draws a disabled label at.
        private static let disabledOpacity = 0.5

        private var shift: Double {
            guard isEnabled, hovering, !configuration.isPressed else { return 0 }
            switch fill {
            case .accent: return 0.06
            case .surface: return theme.isDark ? 0.08 : -0.05
            }
        }

        var body: some View {
            configuration.label
                .brightness(shift)
                .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : Self.disabledOpacity)
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
        }
    }
}
