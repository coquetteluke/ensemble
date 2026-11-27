import Foundation

/// The port the Mac listens on for direct connections from the iPhone, as typed in Settings, Remote.
public enum RemotePort {
    /// Ports below 1024 need administrator rights; 65535 is the highest there is.
    public static let allowed = 1024...65535

    /// Said under the field when what was typed cannot be used.
    public static var rule: String { "The port must be a whole number from \(allowed.lowerBound) to \(allowed.upperBound)." }

    /// The port in `text`, or nil when it is not a whole number in `allowed`. Spaces around it are ignored.
    public static func parse(_ text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Digits only: `Int("+8080")` would also read a sign.
        guard !trimmed.isEmpty, trimmed.allSatisfy({ $0.isASCII && $0.isNumber }), let value = Int(trimmed),
              allowed.contains(value) else { return nil }
        return value
    }
}
