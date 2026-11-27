import Foundation

public extension OpenCodeIntegration.FormField.Option {
    /// One value a sign-in form's field can take. The engine's answers are decoded; this is for sample data in
    /// snapshots and previews, and for tests.
    init(_ value: String, label: String, summary: String? = nil) {
        self.value = value
        self.label = label
        self.summary = summary
    }
}
