import SwiftUI

/// Curated visual themes for Ensemble. Each preset defines coordinated dark and light palettes
/// built around Ensemble's Constellation identity rather than flat monochrome greys.
public enum ThemePreset: String, CaseIterable, Identifiable, Sendable {
    case gray
    case observatory
    case abyss
    case graphite
    case rosewood

    public static let storageKey = "themePreset"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .gray: "Gray"
        case .observatory: "Observatory"
        case .abyss: "Abyss"
        case .graphite: "Graphite"
        case .rosewood: "Rosewood"
        }
    }

    public var summary: String {
        switch self {
        case .gray: "Neutral greys with a light grey accent"
        case .observatory: "Deep celestial indigo slate with luminous violet and aurora teal"
        case .abyss: "High-contrast midnight obsidian with aurora teal"
        case .graphite: "Crisp cool studio steel with electric cobalt"
        case .rosewood: "Nocturnal twilight plum with nebula rose"
        }
    }

    public var darkAccentHex: UInt32 {
        switch self {
        case .gray: 0xD6D6D6
        case .observatory: 0x8274FF
        case .abyss: 0x26CEA8
        case .graphite: 0x5294FF
        case .rosewood: 0xEB6CA8
        }
    }

    public var darkSurfaceHex: UInt32 {
        switch self {
        case .gray: 0x1C1C1C
        case .observatory: 0x131825
        case .abyss: 0x0B0E14
        case .graphite: 0x151820
        case .rosewood: 0x181220
        }
    }

    public var darkSecondaryHex: UInt32 {
        switch self {
        case .gray: 0x9A9A9A
        case .observatory: 0x2ED6B3
        case .abyss: 0x8274FF
        case .graphite: 0x9B7BFF
        case .rosewood: 0xF5AE3B
        }
    }

    public static func saved(_ defaults: UserDefaults = .standard) -> ThemePreset {
        defaults.string(forKey: storageKey).flatMap(ThemePreset.init(rawValue:)) ?? .gray
    }
}

/// Ensemble's colours. Dark Gray is the default; light follows the same structure.
/// Views read it with `@Environment(\.theme)`; `.ensembleTheme()` picks the palette from the colour scheme and preset.
public struct Theme: Sendable {
    public var isDark: Bool
    /// Window zoom (1 = 100%). Every font size and metric goes through `font(size:)` and `z(_:)`,
    /// so zooming re-lays out crisp text and controls instead of scaling a bitmap.
    public var scale: CGFloat = 1
    /// The font agents write in, chosen in Settings (`FontStore`). `.ensembleTheme()` fills it in.
    public var chatFont: AppFont = FontRole.chat.standard
    /// The font of everything else, chosen the same way.
    public var interfaceFont: AppFont = FontRole.interface.standard

    // Surfaces
    /// Outer window frame behind the floating stage and inspector panes.
    public var canvas: Color
    public var sidebar: Color
    public var background: Color
    public var panel: Color
    public var elevated: Color
    public var elevatedHover: Color
    public var codeBackground: Color
    public var inlineCodeBackground: Color
    public var userBubble: Color
    public var userBubbleBorder: Color
    public var popover: Color

    // Lines and states
    public var separator: Color
    public var border: Color
    public var selection: Color
    public var hover: Color
    public var track: Color

    // Text
    public var textPrimary: Color
    public var textSidebar: Color
    public var textSecondary: Color
    public var textTertiary: Color
    public var inlineCodeText: Color

    // Signals
    public var accent: Color
    public var accentSecondary: Color
    public var onAccent: Color
    public var danger: Color
    public var success: Color
    public var warning: Color

    // Diffs
    public var diffAddBackground: Color
    public var diffRemoveBackground: Color
    public var diffAddText: Color
    public var diffRemoveText: Color
    public var diffHunkBackground: Color

    // Syntax
    public var syntaxKeyword: Color
    public var syntaxString: Color
    public var syntaxComment: Color
    public var syntaxNumber: Color
    public var syntaxType: Color

    // Context categories
    public var contextBlue: Color
    public var contextOrange: Color
    public var contextTeal: Color
    public var contextAmber: Color
    public var contextGrey: Color
    public var contextBuffer: Color

    public static let dark = Theme.palette(dark: true, preset: .gray)
    public static let light = Theme.palette(dark: false, preset: .gray)

    public static func palette(dark: Bool, preset: ThemePreset) -> Theme {
        switch (dark, preset) {
        case (true, .gray): return grayDark
        case (false, .gray): return grayLight
        case (true, .observatory): return observatoryDark
        case (false, .observatory): return observatoryLight
        case (true, .abyss): return abyssDark
        case (false, .abyss): return abyssLight
        case (true, .graphite): return graphiteDark
        case (false, .graphite): return graphiteLight
        case (true, .rosewood): return rosewoodDark
        case (false, .rosewood): return rosewoodLight
        }
    }

    private static let observatoryDark = Theme(
        isDark: true,
        canvas: Color(hex: 0x0A0D15),
        sidebar: Color(hex: 0x0E121D),
        background: Color(hex: 0x131826),
        panel: Color(hex: 0x101522),
        elevated: Color(hex: 0x1A2033),
        elevatedHover: Color(hex: 0x222A42),
        codeBackground: Color(hex: 0x0B0F1A),
        inlineCodeBackground: Color(hex: 0x20273E),
        userBubble: Color(hex: 0x1D253E),
        userBubbleBorder: Color(hex: 0x8274FF).opacity(0.28),
        popover: Color(hex: 0x161C2E),
        separator: Color(hex: 0x20273D),
        border: Color(hex: 0x2B3450),
        selection: Color(hex: 0x222B47),
        hover: Color(hex: 0x182034),
        track: Color(hex: 0x222940),
        textPrimary: Color(hex: 0xF1F4FB),
        textSidebar: Color(hex: 0xCBD3E8),
        textSecondary: Color(hex: 0x8F9BB8),
        textTertiary: Color(hex: 0x626E8C),
        inlineCodeText: Color(hex: 0xD9D0FF),
        accent: Color(hex: 0x8274FF),
        accentSecondary: Color(hex: 0x2ED6B3),
        onAccent: .white,
        danger: Color(hex: 0xF25F6E),
        success: Color(hex: 0x2ED6A1),
        warning: Color(hex: 0xF5AE3B),
        diffAddBackground: Color(hex: 0x2ED6A1).opacity(0.14),
        diffRemoveBackground: Color(hex: 0xF25F6E).opacity(0.15),
        diffAddText: Color(hex: 0x4CE3B2),
        diffRemoveText: Color(hex: 0xFF838F),
        diffHunkBackground: Color(hex: 0x8274FF).opacity(0.10),
        syntaxKeyword: Color(hex: 0xC69CFF),
        syntaxString: Color(hex: 0x7CE0B8),
        syntaxComment: Color(hex: 0x65718F),
        syntaxNumber: Color(hex: 0xF5B26B),
        syntaxType: Color(hex: 0x7CC8FF),
        contextBlue: Color(hex: 0x4DA3FF),
        contextOrange: Color(hex: 0xF07846),
        contextTeal: Color(hex: 0x2ED6B3),
        contextAmber: Color(hex: 0xF5AE3B),
        contextGrey: Color(hex: 0x8A95B2),
        contextBuffer: Color(hex: 0x525D7A)
    )

    private static let observatoryLight = Theme(
        isDark: false,
        canvas: Color(hex: 0xE6ECF6),
        sidebar: Color(hex: 0xEDF1FA),
        background: Color(hex: 0xFAFBFD),
        panel: Color(hex: 0xF3F6FC),
        elevated: Color(hex: 0xFFFFFF),
        elevatedHover: Color(hex: 0xF2F5FC),
        codeBackground: Color(hex: 0xF1F4FB),
        inlineCodeBackground: Color(hex: 0xE7ECF7),
        userBubble: Color(hex: 0xECEEFF),
        userBubbleBorder: Color(hex: 0x5E4CE6).opacity(0.22),
        popover: Color(hex: 0xFFFFFF),
        separator: Color(hex: 0xDFE5F2),
        border: Color(hex: 0xD2DBEE),
        selection: Color(hex: 0xE2E6F7),
        hover: Color(hex: 0xE8ECF8),
        track: Color(hex: 0xDCE2F0),
        textPrimary: Color(hex: 0x131828),
        textSidebar: Color(hex: 0x262E45),
        textSecondary: Color(hex: 0x586380),
        textTertiary: Color(hex: 0x8590AD),
        inlineCodeText: Color(hex: 0x4A38C7),
        accent: Color(hex: 0x5E4CE6),
        accentSecondary: Color(hex: 0x0E9F84),
        onAccent: .white,
        danger: Color(hex: 0xD83C4C),
        success: Color(hex: 0x15946B),
        warning: Color(hex: 0xBD7A14),
        diffAddBackground: Color(hex: 0x15946B).opacity(0.12),
        diffRemoveBackground: Color(hex: 0xD83C4C).opacity(0.11),
        diffAddText: Color(hex: 0x127B58),
        diffRemoveText: Color(hex: 0xC62838),
        diffHunkBackground: Color(hex: 0x5E4CE6).opacity(0.07),
        syntaxKeyword: Color(hex: 0x7A3CE0),
        syntaxString: Color(hex: 0x197C5A),
        syntaxComment: Color(hex: 0x8590AD),
        syntaxNumber: Color(hex: 0xBA5E14),
        syntaxType: Color(hex: 0x1C6DB8),
        contextBlue: Color(hex: 0x2E80EB),
        contextOrange: Color(hex: 0xE06526),
        contextTeal: Color(hex: 0x0D9A7F),
        contextAmber: Color(hex: 0xC7830A),
        contextGrey: Color(hex: 0x9CA6BF),
        contextBuffer: Color(hex: 0x7A85A0)
    )

    /// Neutral greys (no blue or warm cast) with a light grey accent: the default.
    private static let grayDark: Theme = {
        var t = observatoryDark
        t.canvas = Color(hex: 0x141414)
        t.sidebar = Color(hex: 0x161616)
        t.background = Color(hex: 0x1C1C1C)
        t.panel = Color(hex: 0x181818)
        t.elevated = Color(hex: 0x262626)
        t.elevatedHover = Color(hex: 0x2E2E2E)
        t.codeBackground = Color(hex: 0x151515)
        t.inlineCodeBackground = Color(hex: 0x2E2E2E)
        t.userBubble = Color(hex: 0x2A2A2A)
        t.userBubbleBorder = Color.white.opacity(0.07)
        t.popover = Color(hex: 0x262626)
        t.separator = Color(hex: 0x272727)
        t.border = Color(hex: 0x343434)
        t.selection = Color(hex: 0x2C2C2C)
        t.hover = Color(hex: 0x232323)
        t.track = Color(hex: 0x2E2E2E)
        t.textPrimary = Color(hex: 0xF2F2F2)
        t.textSidebar = Color(hex: 0xD4D4D4)
        t.textSecondary = Color(hex: 0xA0A0A0)
        t.textTertiary = Color(hex: 0x8A8A8A)
        t.inlineCodeText = Color(hex: 0xE4E4E4)
        t.accent = Color(hex: 0xD6D6D6)
        t.accentSecondary = Color(hex: 0x9A9A9A)
        t.onAccent = Color(hex: 0x161616)
        t.diffHunkBackground = Color.white.opacity(0.05)
        t.syntaxComment = Color(hex: 0x6E6E6E)
        t.contextGrey = Color(hex: 0x959595)
        t.contextBuffer = Color(hex: 0x5E5E5E)
        return t
    }()

    private static let grayLight: Theme = {
        var t = observatoryLight
        t.canvas = Color(hex: 0xEDEDED)
        t.sidebar = Color(hex: 0xF2F2F2)
        t.background = Color(hex: 0xFBFBFB)
        t.panel = Color(hex: 0xF6F6F6)
        t.elevated = Color(hex: 0xFFFFFF)
        t.elevatedHover = Color(hex: 0xF3F3F3)
        t.codeBackground = Color(hex: 0xF3F3F3)
        t.inlineCodeBackground = Color(hex: 0xEBEBEB)
        t.userBubble = Color(hex: 0xEFEFEF)
        t.userBubbleBorder = Color.black.opacity(0.06)
        t.popover = Color(hex: 0xFFFFFF)
        t.separator = Color(hex: 0xE6E6E6)
        t.border = Color(hex: 0xDCDCDC)
        t.selection = Color(hex: 0xE4E4E4)
        t.hover = Color(hex: 0xEAEAEA)
        t.track = Color(hex: 0xE0E0E0)
        t.textPrimary = Color(hex: 0x1C1C1C)
        t.textSidebar = Color(hex: 0x2E2E2E)
        t.textSecondary = Color(hex: 0x6B6B6B)
        t.textTertiary = Color(hex: 0x737373)
        t.inlineCodeText = Color(hex: 0x333333)
        t.accent = Color(hex: 0x2B2B2B)
        t.accentSecondary = Color(hex: 0x6B6B6B)
        t.onAccent = .white
        t.diffHunkBackground = Color.black.opacity(0.04)
        t.syntaxComment = Color(hex: 0x999999)
        t.contextGrey = Color(hex: 0xA0A0A0)
        t.contextBuffer = Color(hex: 0x808080)
        return t
    }()

    private static let abyssDark: Theme = {
        var t = observatoryDark
        t.canvas = Color(hex: 0x05070B)
        t.sidebar = Color(hex: 0x080B11)
        t.background = Color(hex: 0x0C1018)
        t.panel = Color(hex: 0x090D14)
        t.elevated = Color(hex: 0x131924)
        t.elevatedHover = Color(hex: 0x1A2231)
        t.codeBackground = Color(hex: 0x070A10)
        t.userBubble = Color(hex: 0x112428)
        t.userBubbleBorder = Color(hex: 0x26CEA8).opacity(0.30)
        t.popover = Color(hex: 0x101621)
        t.separator = Color(hex: 0x1A2230)
        t.border = Color(hex: 0x243043)
        t.selection = Color(hex: 0x16292E)
        t.hover = Color(hex: 0x121925)
        t.accent = Color(hex: 0x26CEA8)
        t.accentSecondary = Color(hex: 0x8274FF)
        t.onAccent = Color(hex: 0x071311)
        t.inlineCodeText = Color(hex: 0x9EF5DF)
        t.diffHunkBackground = Color(hex: 0x26CEA8).opacity(0.10)
        return t
    }()

    private static let abyssLight: Theme = {
        var t = observatoryLight
        t.canvas = Color(hex: 0xE5F0EE)
        t.sidebar = Color(hex: 0xECF5F3)
        t.panel = Color(hex: 0xF2F8F7)
        t.userBubble = Color(hex: 0xE4F6F1)
        t.userBubbleBorder = Color(hex: 0x0C8F73).opacity(0.24)
        t.selection = Color(hex: 0xDCF0EB)
        t.accent = Color(hex: 0x0C8F73)
        t.accentSecondary = Color(hex: 0x5E4CE6)
        t.inlineCodeText = Color(hex: 0x0B755E)
        return t
    }()

    private static let graphiteDark: Theme = {
        var t = observatoryDark
        t.canvas = Color(hex: 0x0D0F14)
        t.sidebar = Color(hex: 0x11141B)
        t.background = Color(hex: 0x151820)
        t.panel = Color(hex: 0x12151D)
        t.elevated = Color(hex: 0x1D212B)
        t.elevatedHover = Color(hex: 0x252B38)
        t.codeBackground = Color(hex: 0x0E1117)
        t.userBubble = Color(hex: 0x1C2536)
        t.userBubbleBorder = Color(hex: 0x5294FF).opacity(0.28)
        t.popover = Color(hex: 0x191D27)
        t.separator = Color(hex: 0x232834)
        t.border = Color(hex: 0x2F3646)
        t.selection = Color(hex: 0x212B3E)
        t.hover = Color(hex: 0x1B202B)
        t.accent = Color(hex: 0x5294FF)
        t.accentSecondary = Color(hex: 0x9B7BFF)
        t.inlineCodeText = Color(hex: 0xBFD8FF)
        t.diffHunkBackground = Color(hex: 0x5294FF).opacity(0.10)
        return t
    }()

    private static let graphiteLight: Theme = {
        var t = observatoryLight
        t.canvas = Color(hex: 0xE7EAEF)
        t.sidebar = Color(hex: 0xEFF1F5)
        t.panel = Color(hex: 0xF4F6F9)
        t.userBubble = Color(hex: 0xE8F0FE)
        t.userBubbleBorder = Color(hex: 0x2A6DE0).opacity(0.22)
        t.selection = Color(hex: 0xE0E9F8)
        t.accent = Color(hex: 0x2A6DE0)
        t.accentSecondary = Color(hex: 0x6D4EE8)
        t.inlineCodeText = Color(hex: 0x1D54B8)
        return t
    }()

    private static let rosewoodDark: Theme = {
        var t = observatoryDark
        t.canvas = Color(hex: 0x0E0B13)
        t.sidebar = Color(hex: 0x130E1A)
        t.background = Color(hex: 0x181221)
        t.panel = Color(hex: 0x140F1C)
        t.elevated = Color(hex: 0x21192E)
        t.elevatedHover = Color(hex: 0x2A203A)
        t.codeBackground = Color(hex: 0x0F0B16)
        t.userBubble = Color(hex: 0x2C1B34)
        t.userBubbleBorder = Color(hex: 0xEB6CA8).opacity(0.30)
        t.popover = Color(hex: 0x1D1629)
        t.separator = Color(hex: 0x292038)
        t.border = Color(hex: 0x372B4A)
        t.selection = Color(hex: 0x302140)
        t.hover = Color(hex: 0x21192E)
        t.accent = Color(hex: 0xEB6CA8)
        t.accentSecondary = Color(hex: 0xF5AE3B)
        t.inlineCodeText = Color(hex: 0xFFD0E7)
        t.diffHunkBackground = Color(hex: 0xEB6CA8).opacity(0.10)
        return t
    }()

    private static let rosewoodLight: Theme = {
        var t = observatoryLight
        t.canvas = Color(hex: 0xF2EBF1)
        t.sidebar = Color(hex: 0xF7F1F6)
        t.panel = Color(hex: 0xFAF5F9)
        t.userBubble = Color(hex: 0xFBEAF2)
        t.userBubbleBorder = Color(hex: 0xC93B7E).opacity(0.22)
        t.selection = Color(hex: 0xF4E2EC)
        t.accent = Color(hex: 0xC93B7E)
        t.accentSecondary = Color(hex: 0xC77C14)
        t.inlineCodeText = Color(hex: 0xA62B66)
        return t
    }()

    /// Interface font at `size` points times the zoom: the chosen interface font for the default design (Inter
    /// unless another is chosen), the system fonts for `.monospaced` (SF Mono) and the other designs.
    public func font(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        switch design {
        case .default:
            return interfaceFont.font(size: size * scale, weight: weight)
        default:
            return .system(size: size * scale, weight: weight, design: design)
        }
    }

    /// Font for what an agent writes: the chosen chat font, at the zoom. See `AppFont`.
    public func messageFont(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        chatFont.font(size: size * scale, weight: weight)
    }

    /// Letter spacing for agent text at `size` (the interface size passed to `messageFont`).
    public func messageTracking(_ size: CGFloat) -> CGFloat { chatFont.tracking(size) * scale }

    /// Extra space between lines of agent text at `size`.
    public func messageLineSpacing(_ size: CGFloat) -> CGFloat { chatFont.lineSpacing(size) * scale }

    /// A length (padding, row height, corner radius, icon size) times the zoom.
    public func z(_ value: CGFloat) -> CGFloat { value * scale }

    /// Fills for things that sit on a raised surface (a popover or a card). The plain `hover`, `selection` and
    /// `track` are tuned for the window background and the sidebar. In dark mode they are within a shade of the
    /// raised surfaces, so there they cannot be seen.
    public var raisedFill: Color { isDark ? Color.white.opacity(0.07) : hover }
    public var raisedHover: Color { isDark ? Color.white.opacity(0.05) : hover }
    public var raisedSelection: Color { isDark ? Color.white.opacity(0.10) : selection }
    /// The track of a switch that is off, visible on a card as well as on the window background.
    public var switchOffTrack: Color { isDark ? Color.white.opacity(0.16) : track }

    /// Colour for a context category key (see `ContextBreakdown.Category.key`).
    public func contextColor(for key: String) -> Color {
        switch key {
        case "messages": contextBlue
        case "tools", "mcp", "mcpTools": contextOrange
        case "systemTools": contextTeal
        case "systemPrompt": contextAmber
        case "buffer": contextBuffer
        case "free": track
        default: contextGrey
        }
    }
}

/// How agent text is set when no chat font has been chosen: `AppFont.standard` (Ensemble Serif, see
/// `EnsembleFonts` and tools/fonts/README.md), at the interface size with normal letter spacing and lines
/// about 1.6 times the type size apart. Views take the chosen font from `Theme.messageFont` instead.
public enum MessageType {
    public static let scale: CGFloat = AppFont.standard.scale
    public static let trackingRatio: CGFloat = AppFont.standard.trackingRatio
    public static let lineSpacingRatio: CGFloat = AppFont.standard.lineSpacingRatio

    /// The default chat font at `size` points (already zoomed or scaled for Dynamic Type), not scaled again.
    public static func font(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        AppFont.standard.font(size: size, weight: weight)
    }

    /// The serif size that matches interface text of `size` points.
    public static func size(_ size: CGFloat) -> CGFloat { size * scale }
    public static func tracking(_ size: CGFloat) -> CGFloat { AppFont.standard.tracking(size) }
    public static func lineSpacing(_ size: CGFloat) -> CGFloat { AppFont.standard.lineSpacing(size) }
}


public extension Color {
    /// `Color(hex: 0x8B7CF6)`.
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }

    /// Parses `#RRGGBB` (as stored in `AgentSpec.colorHex`). Falls back to grey.
    init(hexString: String) {
        let cleaned = hexString.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        self.init(hex: UInt32(cleaned, radix: 16) ?? 0x959595)
    }
}

public extension EnvironmentValues {
    @Entry var theme: Theme = .dark
    /// True while rendering PNG snapshots with `ImageRenderer`. Views swap platform-backed controls
    /// (scroll views, text fields) for plain SwiftUI equivalents so everything draws.
    @Entry var isSnapshot: Bool = false
    /// The session's folder, used to show paths relative to the project.
    @Entry var sessionDirectory: String = ""
    /// Window zoom factor (1 = 100%), read by `.ensembleTheme()`.
    @Entry var zoom: CGFloat = 1
    /// Optional theme preset override (used by snapshots and theme previews).
    @Entry var themePresetOverride: ThemePreset? = nil
}

/// Zoom steps for View > Zoom In / Zoom Out / Actual Size.
public enum Zoom {
    /// 70% to 200% in steps of 5%, so one press of Command-plus or Command-minus is a small change.
    public static let steps: [Double] = stride(from: 70, through: 200, by: 5).map { Double($0) / 100 }
    public static let storageKey = "zoom"

    public static func zoomIn(from current: Double) -> Double {
        steps.first { $0 > current + 0.001 } ?? steps.last ?? 1
    }

    public static func zoomOut(from current: Double) -> Double {
        steps.last { $0 < current - 0.001 } ?? steps.first ?? 1
    }

    /// Snaps a stored value to the nearest step.
    public static func clamped(_ value: Double) -> Double {
        steps.min { abs($0 - value) < abs($1 - value) } ?? 1
    }

    /// "125%".
    public static func label(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }
}

private struct ThemeProvider: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.zoom) private var zoom
    @Environment(\.themePresetOverride) private var presetOverride
    @AppStorage(ThemePreset.storageKey) private var savedPreset = ThemePreset.gray.rawValue

    func body(content: Content) -> some View {
        let preset = presetOverride ?? ThemePreset(rawValue: savedPreset) ?? .gray
        var theme = Theme.palette(dark: scheme == .dark, preset: preset)
        theme.scale = zoom
        // Read here, so every window that uses the theme redraws when a font choice changes.
        theme.chatFont = FontStore.shared.chat
        theme.interfaceFont = FontStore.shared.interface
        return content
            .environment(\.theme, theme)
            // Text that sets no font of its own (form labels, alerts inside the window) uses the interface font too.
            .font(theme.font(size: 13))
            .tint(theme.accent)
    }
}

public extension View {
    /// Sets `\.theme` from the current colour scheme, `\.zoom` and the chosen fonts.
    func ensembleTheme() -> some View { modifier(ThemeProvider()) }
}
