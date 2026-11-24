import SwiftUI

/// Colours and shapes for the iPhone remote: Observatory midnight-indigo surfaces matching the Mac app.
enum RemoteTheme {
    static let background = Color(red: 0.055, green: 0.071, blue: 0.114)      // #0E121D
    static let card = Color(red: 0.094, green: 0.118, blue: 0.184)            // #181E2F
    static let cardRaised = Color(red: 0.125, green: 0.157, blue: 0.243)      // #20283E
    static let stroke = Color(red: 0.173, green: 0.212, blue: 0.314)          // #2C3650
    static let primaryText = Color(red: 0.945, green: 0.957, blue: 0.984)     // #F1F4FB
    static let secondaryText = Color(red: 0.561, green: 0.608, blue: 0.722)   // #8F9BB8
    static let tertiaryText = Color(red: 0.384, green: 0.431, blue: 0.549)    // #626E8C
    static let userBubble = Color(red: 0.114, green: 0.145, blue: 0.243)      // #1D253E
    static let accentSecondary = Color(red: 0.180, green: 0.839, blue: 0.702) // #2ED6B3
    static let success = Color(red: 0.180, green: 0.839, blue: 0.631)         // #2ED6A1
    static let warning = Color(red: 0.961, green: 0.682, blue: 0.231)         // #F5AE3B
    static let danger = Color(red: 0.949, green: 0.373, blue: 0.431)          // #F25F6E

    static let cornerRadius: CGFloat = 15
}

extension Color {
    /// Parses `#RRGGBB`; grey when unreadable.
    init(remoteHex: String) {
        let cleaned = remoteHex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        let value = UInt32(cleaned, radix: 16) ?? 0x959595
        self.init(.sRGB,
                  red: Double((value >> 16) & 0xFF) / 255,
                  green: Double((value >> 8) & 0xFF) / 255,
                  blue: Double(value & 0xFF) / 255,
                  opacity: 1)
    }
}

struct RemoteCard: ViewModifier {
    var padding: CGFloat = 14
    var selected = false

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? RemoteTheme.cardRaised : RemoteTheme.card,
                        in: RoundedRectangle(cornerRadius: RemoteTheme.cornerRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: RemoteTheme.cornerRadius, style: .continuous)
                .strokeBorder(selected ? Color.accentColor : RemoteTheme.stroke.opacity(0.6), lineWidth: selected ? 1.5 : 0.5))
    }
}

extension View {
    func remoteCard(padding: CGFloat = 14, selected: Bool = false) -> some View {
        modifier(RemoteCard(padding: padding, selected: selected))
    }

    /// Screen background for lists and scroll views.
    func remoteScreen() -> some View {
        self
            .scrollContentBackground(.hidden)
            .background(RemoteTheme.background.ignoresSafeArea())
    }
}

/// Small rounded label, e.g. a room state or a permission kind.
struct Chip: View {
    var text: String
    var color: Color = RemoteTheme.secondaryText

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(color.opacity(0.14), in: Capsule())
    }
}

enum RemoteFormat {
    static func cost(_ usd: Double) -> String {
        usd < 0.01 && usd > 0 ? "<$0.01" : usd.formatted(.currency(code: "USD").precision(.fractionLength(2)))
    }

    static func tokens(_ n: Int) -> String {
        n >= 1_000_000 ? String(format: "%.1fM", Double(n) / 1_000_000)
            : n >= 1_000 ? String(format: "%.1fk", Double(n) / 1_000) : "\(n)"
    }

    static func age(_ date: Date, now: Date = Date()) -> String {
        let s = max(0, now.timeIntervalSince(date))
        if s < 60 { return "now" }
        if s < 3600 { return "\(Int(s / 60))m" }
        if s < 86_400 { return "\(Int(s / 3600))h" }
        return "\(Int(s / 86_400))d"
    }

    static func folderName(_ path: String) -> String {
        (path as NSString).lastPathComponent
    }
}
