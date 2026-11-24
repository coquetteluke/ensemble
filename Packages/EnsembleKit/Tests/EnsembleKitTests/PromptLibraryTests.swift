import Foundation
import Testing
@testable import EnsembleKit

@Suite @MainActor struct PromptLibraryTests {
    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("ensemble-prompts-\(UUID().uuidString).json")
    }

    @Test func startsWithBuiltInPrompts() {
        let store = PromptLibraryStore(fileURL: nil)
        #expect(store.allPrompts.count == PromptLibraryStore.builtIn.count)
        #expect(store.allPrompts.allSatisfy { $0.isBuiltIn })
        #expect(store.allPrompts.contains { $0.title == "Deep code review" })
    }

    @Test func addUpdateDeleteAndPersistCustomPrompts() throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }

        let store = PromptLibraryStore(fileURL: url)
        let created = try #require(store.add(title: "Benchmark Swift", category: "Perf", body: "Profile hot paths with Instruments."))
        #expect(!created.isBuiltIn)
        #expect(store.customPrompts.count == 1)
        #expect(store.allPrompts.first?.id == created.id)

        var updated = created
        updated.title = "Benchmark hot path"
        updated.category = "Speed"
        updated.body = "Measure allocations."
        store.update(updated)
        #expect(store.customPrompts.first?.title == "Benchmark hot path")
        #expect(store.customPrompts.first?.category == "Speed")

        let reloaded = PromptLibraryStore(fileURL: url)
        #expect(reloaded.customPrompts.count == 1)
        #expect(reloaded.customPrompts.first?.title == "Benchmark hot path")
        #expect(reloaded.customPrompts.first?.body == "Measure allocations.")

        reloaded.delete(created.id)
        #expect(reloaded.customPrompts.isEmpty)
        let afterDelete = PromptLibraryStore(fileURL: url)
        #expect(afterDelete.customPrompts.isEmpty)
    }

    @Test func searchAndCategoryFilterMatchExpectedPrompts() {
        let store = PromptLibraryStore(fileURL: nil)
        _ = store.add(title: "SQL query check", category: "Database", body: "Check missing indexes.")

        let byQuery = store.search("index")
        #expect(byQuery.count == 1)
        #expect(byQuery.first?.title == "SQL query check")

        let byCategory = store.search("", category: "Debug")
        #expect(!byCategory.isEmpty)
        #expect(byCategory.allSatisfy { $0.category == "Debug" })

        #expect(store.categories.contains("Database"))
        #expect(store.categories.contains("Review"))
    }
}
