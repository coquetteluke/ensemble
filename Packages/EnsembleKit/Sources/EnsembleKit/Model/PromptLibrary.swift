import Foundation
import Observation

/// A reusable prompt snippet stored in the Prompt Library.
public struct SavedPrompt: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var title: String
    public var category: String
    public var body: String
    public var isBuiltIn: Bool
    public var createdAt: Date

    public init(id: UUID = UUID(), title: String, category: String = "Custom", body: String,
                isBuiltIn: Bool = false, createdAt: Date = Date()) {
        self.id = id
        self.title = title
        self.category = category
        self.body = body
        self.isBuiltIn = isBuiltIn
        self.createdAt = createdAt
    }

    public func matches(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return true }
        return title.localizedCaseInsensitiveContains(q)
            || category.localizedCaseInsensitiveContains(q)
            || body.localizedCaseInsensitiveContains(q)
    }
}

/// Persists user-saved prompt snippets alongside curated built-in developer prompts.
@MainActor
@Observable
public final class PromptLibraryStore {
    /// The app's prompt library. It is saved to `defaultURL` only in the app itself, started normally; in a test runner,
    /// a preview run or a snapshot render it lives in memory, so none of them reads or changes the user's prompts.
    public static let shared = PromptLibraryStore(fileURL: PromptLibraryStore.appURL())

    public static var defaultURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("Ensemble", isDirectory: true).appendingPathComponent("prompts.json")
    }

    /// `defaultURL` for the app itself; nil for sample data runs and for anything that is not the app (`SavedFilesGuard`).
    public static func appURL(isPreview: Bool = SavedFilesGuard.usesSampleData(), bundle: Bundle = .main) -> URL? {
        SavedFilesGuard.appFile(defaultURL, isPreview: isPreview, bundle: bundle)
    }

    public static let builtIn: [SavedPrompt] = [
        SavedPrompt(
            id: UUID(uuidString: "A1000001-0000-4000-8000-000000000001")!,
            title: "Deep code review",
            category: "Review",
            body: "Review the recent changes carefully for logic bugs, race conditions, security flaws, and missing edge cases. List concrete findings by severity with file paths and line numbers.",
            isBuiltIn: true,
            createdAt: Date(timeIntervalSince1970: 1_700_000_001)
        ),
        SavedPrompt(
            id: UUID(uuidString: "A1000001-0000-4000-8000-000000000002")!,
            title: "Write unit tests",
            category: "Testing",
            body: "Write focused unit tests covering the happy path, boundary conditions, and error handling for the recently modified code. Run the test suite and verify everything passes.",
            isBuiltIn: true,
            createdAt: Date(timeIntervalSince1970: 1_700_000_002)
        ),
        SavedPrompt(
            id: UUID(uuidString: "A1000001-0000-4000-8000-000000000003")!,
            title: "Fix failing tests",
            category: "Debug",
            body: "Run the test suite, diagnose the root cause of every failure without papering over it, implement clean fixes, and re-run until all tests pass.",
            isBuiltIn: true,
            createdAt: Date(timeIntervalSince1970: 1_700_000_003)
        ),
        SavedPrompt(
            id: UUID(uuidString: "A1000001-0000-4000-8000-000000000004")!,
            title: "Explain architecture",
            category: "Understand",
            body: "Trace the architecture of this area from entry point to state persistence. Highlight key abstractions, data flow, and any hidden coupling.",
            isBuiltIn: true,
            createdAt: Date(timeIntervalSince1970: 1_700_000_004)
        ),
        SavedPrompt(
            id: UUID(uuidString: "A1000001-0000-4000-8000-000000000005")!,
            title: "Refactor for clarity",
            category: "Refactor",
            body: "Simplify the selected implementation for readability and maintainability without changing external behavior. Keep the diff tight and verify tests still pass.",
            isBuiltIn: true,
            createdAt: Date(timeIntervalSince1970: 1_700_000_005)
        ),
        SavedPrompt(
            id: UUID(uuidString: "A1000001-0000-4000-8000-000000000006")!,
            title: "Security audit",
            category: "Security",
            body: "Audit this code for injection vectors, path traversal, auth bypass, secret leakage, and unsafe concurrency. Report concrete exploit paths and fixes.",
            isBuiltIn: true,
            createdAt: Date(timeIntervalSince1970: 1_700_000_006)
        ),
    ]

    public private(set) var customPrompts: [SavedPrompt] = []
    /// Where the saved prompts are kept; nil keeps them in memory.
    @ObservationIgnored public let fileURL: URL?

    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL
        load()
    }

    public var allPrompts: [SavedPrompt] {
        customPrompts + Self.builtIn
    }

    public var categories: [String] {
        var seen: Set<String> = []
        var out: [String] = []
        for prompt in allPrompts {
            let cat = prompt.category.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cat.isEmpty, seen.insert(cat).inserted { out.append(cat) }
        }
        return out
    }

    public func search(_ query: String, category: String? = nil) -> [SavedPrompt] {
        allPrompts.filter { prompt in
            if let category, !category.isEmpty, prompt.category.caseInsensitiveCompare(category) != .orderedSame {
                return false
            }
            return prompt.matches(query)
        }
    }

    @discardableResult
    public func add(title: String, category: String = "Custom", body: String) -> SavedPrompt? {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanCat = category.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty, !cleanBody.isEmpty else { return nil }
        let prompt = SavedPrompt(title: cleanTitle, category: cleanCat.isEmpty ? "Custom" : cleanCat, body: cleanBody, isBuiltIn: false)
        customPrompts.insert(prompt, at: 0)
        save()
        return prompt
    }

    public func update(_ prompt: SavedPrompt) {
        guard !prompt.isBuiltIn, let idx = customPrompts.firstIndex(where: { $0.id == prompt.id }) else { return }
        customPrompts[idx] = prompt
        save()
    }

    public func delete(_ id: UUID) {
        let before = customPrompts.count
        customPrompts.removeAll { $0.id == id }
        if customPrompts.count != before { save() }
    }

    private func load() {
        guard let fileURL, let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([SavedPrompt].self, from: data) else { return }
        customPrompts = decoded.map {
            var copy = $0
            copy.isBuiltIn = false
            return copy
        }
    }

    private func save() {
        guard let fileURL else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(customPrompts)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            // Silently ignore non-critical local snippet persistence errors.
        }
    }
}
