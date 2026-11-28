import SwiftUI
import EnsembleKit

// MARK: - Form style

/// Draws each `Section` of a settings `Form` as a header, a rounded card of rows with thin lines between them, and a
/// footer, in Ensemble's colours instead of the grey grouped boxes of `.formStyle(.grouped)`. The form does not
/// scroll by itself: `SettingsPage` puts it in a scroll view.
struct EnsembleFormStyle: FormStyle {
    func makeBody(configuration: Configuration) -> some View {
        EnsembleFormBody(content: configuration.content)
    }
}

extension EnvironmentValues {
    /// Leaves out the first section's header, for a settings page whose title already says the same.
    @Entry var settingsHidesFirstHeader = false
}

private struct EnsembleFormBody<Content: View>: View {
    let content: Content
    @Environment(\.theme) private var theme
    @Environment(\.settingsHidesFirstHeader) private var hidesFirstHeader

    var body: some View {
        Group(sections: content) { sections in
            VStack(alignment: .leading, spacing: theme.z(24)) {
                ForEach(Array(sections.enumerated()), id: \.element.id) { position, section in
                    sectionView(section, showsHeader: !(hidesFirstHeader && position == 0))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sectionView(_ section: SectionConfiguration, showsHeader: Bool) -> some View {
                VStack(alignment: .leading, spacing: theme.z(8)) {
                    if showsHeader, !section.header.isEmpty {
                        VStack(alignment: .leading, spacing: theme.z(2)) {
                            ForEach(subviews: section.header) { $0 }
                        }
                        .font(theme.font(size: 12.5, weight: .semibold))
                        .foregroundStyle(theme.textSecondary)
                        .padding(.horizontal, theme.z(4))
                    }
                    if !section.content.isEmpty {
                        SettingsCard {
                            ForEach(Array(section.content.enumerated()), id: \.element.id) { index, row in
                                if index > 0 {
                                    HLine(color: theme.border.opacity(theme.isDark ? 0.9 : 0.7))
                                        .padding(.leading, theme.z(14))
                                }
                                row
                                    .padding(.horizontal, theme.z(14))
                                    .padding(.vertical, theme.z(7))
                                    .frame(maxWidth: .infinity, minHeight: theme.z(42), alignment: .leading)
                            }
                        }
                    }
                    if !section.footer.isEmpty {
                        VStack(alignment: .leading, spacing: theme.z(6)) {
                            ForEach(subviews: section.footer) { $0 }
                        }
                        .font(theme.font(size: 11.5))
                        .foregroundStyle(theme.textTertiary)
                        .lineSpacing(theme.z(1.5))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, theme.z(4))
                    }
                }
    }
}

/// Rounded `theme.elevated` card with a `theme.border` stroke. Rows inside stack with no spacing.
struct SettingsCard<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: theme.z(10), style: .continuous)
                .fill(theme.elevated)
        )
        .overlay(
            RoundedRectangle(cornerRadius: theme.z(10), style: .continuous)
                .strokeBorder(theme.border, lineWidth: 1)
        )
    }
}

// MARK: - Controls

/// `LabeledContent` as a settings row: the label on the left, the value or control on the right.
struct SettingsLabeledContentStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration)
    }

    struct Row: View {
        let configuration: LabeledContentStyleConfiguration
        @Environment(\.theme) private var theme

        var body: some View {
            HStack(alignment: .firstTextBaseline, spacing: theme.z(12)) {
                configuration.label
                Spacer(minLength: theme.z(16))
                configuration.content
                    .foregroundStyle(theme.textSecondary)
                    .multilineTextAlignment(.trailing)
            }
        }
    }
}

/// `CompactSwitchStyle`, dimmed when the switch is disabled.
struct SettingsSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        DimmedSwitch(configuration: configuration)
    }

    struct DimmedSwitch: View {
        let configuration: ToggleStyleConfiguration
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            CompactSwitchStyle().makeBody(configuration: configuration)
                .opacity(isEnabled ? 1 : 0.45)
        }
    }
}

extension View {
    /// Ensemble's look for the controls inside a settings form: themed section cards, small switches, quiet bordered
    /// buttons and label-left rows. Views that set their own style keep it.
    func settingsControls() -> some View {
        self
            .formStyle(EnsembleFormStyle())
            .toggleStyle(SettingsSwitchStyle())
            .buttonStyle(SecondaryButtonStyle())
            .labeledContentStyle(SettingsLabeledContentStyle())
    }
}

// MARK: - Picker

/// One choice in a `SettingsPicker`.
struct SettingsOption<Value: Hashable>: Identifiable {
    let value: Value
    let title: String
    var detail: String?
    var symbol: String?
    /// Colour for the symbol and title (red for a dangerous choice).
    var tint: Color?
    var disabled = false

    var id: Value { value }
}

/// A settings row with a label on the left and an in-app picker on the right: a chip showing the current choice that
/// opens a themed list with a checkmark on the current one. Replaces the system popup `Picker`.
struct SettingsPicker<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [SettingsOption<Value>]
    var menuWidth: CGFloat
    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @State private var open = false
    @State private var hovering = false

    init(_ title: String, selection: Binding<Value>, options: [SettingsOption<Value>], menuWidth: CGFloat = 300) {
        self.title = title
        self._selection = selection
        self.options = options
        self.menuWidth = menuWidth
    }

    private var current: SettingsOption<Value>? { options.first { $0.value == selection } }

    var body: some View {
        HStack(spacing: theme.z(12)) {
            Text(title)
                .foregroundStyle(theme.textPrimary)
            Spacer(minLength: theme.z(12))
            chip
        }
        .opacity(isEnabled ? 1 : 0.45)
    }

    private var chip: some View {
        Button { open.toggle() } label: {
            HStack(spacing: theme.z(6)) {
                if let symbol = current?.symbol {
                    Image(systemName: symbol)
                        .font(theme.font(size: 11.5))
                        .foregroundStyle(current?.tint ?? theme.textSecondary)
                }
                Text(current?.title ?? "Choose")
                    .font(theme.font(size: 12.5))
                    .foregroundStyle(current?.tint ?? theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "chevron.up.chevron.down")
                    .font(theme.font(size: 8.5, weight: .semibold))
                    .foregroundStyle(theme.textTertiary)
            }
            .padding(.horizontal, theme.z(10))
            .frame(height: theme.z(28))
            .frame(maxWidth: theme.z(340))
            .background(
                // The chip sits on a settings card: the plain hover fill is the card's own shade in dark mode.
                RoundedRectangle(cornerRadius: theme.z(7), style: .continuous)
                    .fill(hovering || open ? theme.raisedFill : (theme.isDark ? Color.white.opacity(0.04) : Color.black.opacity(0.035)))
            )
            .overlay(
                RoundedRectangle(cornerRadius: theme.z(7), style: .continuous)
                    .strokeBorder(theme.border, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .onHover { hovering = $0 }
        .popover(isPresented: $open, arrowEdge: .bottom) {
            SettingsPickerMenu(options: options, selection: selection, width: menuWidth) { value in
                selection = value
                open = false
            }
            .ensembleTheme()
        }
        .accessibilityLabel(title)
        .accessibilityValue(current?.title ?? "")
    }
}

/// The list a `SettingsPicker` opens: one row per choice, a checkmark on the current one. Long lists scroll.
private struct SettingsPickerMenu<Value: Hashable>: View {
    let options: [SettingsOption<Value>]
    let selection: Value
    let width: CGFloat
    let onSelect: (Value) -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        Group {
            if options.count > 9 {
                // Long lists (OpenRouter's models) build only the rows on screen.
                ScrollView { rows(lazy: true) }
                    .frame(height: theme.z(380))
            } else {
                rows(lazy: false)
            }
        }
        .frame(width: theme.z(width))
        // Its final height from the first layout: a popover that grows after it opens animates the resize on the
        // main thread, which made the menu stutter open.
        .fixedSize(horizontal: false, vertical: true)
        .background(theme.popover)
    }

    @ViewBuilder private func rows(lazy: Bool) -> some View {
        if lazy {
            LazyVStack(alignment: .leading, spacing: theme.z(2)) { rowList }
                .padding(theme.z(6))
        } else {
            VStack(alignment: .leading, spacing: theme.z(2)) { rowList }
                .padding(theme.z(6))
        }
    }

    private var rowList: some View {
            ForEach(options) { option in
                Button { onSelect(option.value) } label: {
                    HStack(alignment: .top, spacing: theme.z(10)) {
                        if let symbol = option.symbol {
                            Image(systemName: symbol)
                                .font(theme.font(size: 12.5))
                                .foregroundStyle(option.tint ?? theme.textSecondary)
                                .frame(width: theme.z(18), height: theme.z(18))
                        }
                        VStack(alignment: .leading, spacing: theme.z(2)) {
                            Text(option.title)
                                .font(theme.font(size: 13, weight: .medium))
                                .foregroundStyle(option.tint ?? theme.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                            if let detail = option.detail {
                                Text(detail)
                                    .font(theme.font(size: 11.5))
                                    .foregroundStyle(theme.textTertiary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Spacer(minLength: theme.z(8))
                        if option.value == selection {
                            Image(systemName: "checkmark")
                                .font(theme.font(size: 11, weight: .semibold))
                                .foregroundStyle(theme.accent)
                                .frame(height: theme.z(18))
                        }
                    }
                    .padding(.horizontal, theme.z(10))
                    .padding(.vertical, theme.z(option.detail == nil ? 5 : 7))
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                // Rows on a popover: the raised hover fill stays visible there in dark mode.
                .buttonStyle(RowButtonStyle(selected: false, cornerRadius: theme.z(7), raised: true))
                .disabled(option.disabled)
                .opacity(option.disabled ? 0.5 : 1)
            }
    }
}
