import Foundation
import Testing
@testable import EnsembleKit

/// The app-wide scoreboard and prompt library keep to memory everywhere but in the app itself, so a test run, a preview
/// run or a snapshot render never reads or changes the user's `scoreboard.json` and `prompts.json`.
@MainActor
@Suite struct SavedFilesGuardTests {
    /// A folder that looks like an app bundle, removed afterwards.
    private func withFakeApp(_ body: (Bundle) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ensemble-fake-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let appURL = folder.appendingPathComponent("Ensemble.app")
        try FileManager.default.createDirectory(at: appURL, withIntermediateDirectories: true)
        try body(try #require(Bundle(url: appURL)))
    }

    @Test func inATestRunTheSharedStoresHaveNoFile() {
        #expect(!SavedFilesGuard.isApp(), "the test runner is not an app bundle")
        #expect(ModelScoreboardStore.shared.fileURL == nil)
        #expect(PromptLibraryStore.shared.fileURL == nil)
        #expect(ModelScoreboardStore.appURL() == nil)
        #expect(PromptLibraryStore.appURL() == nil)
        #expect(ModelScoreboardStore.appURL(isPreview: false) == nil)
        #expect(PromptLibraryStore.appURL(isPreview: false) == nil)
    }

    @Test func theAppItselfGetsTheRealFiles() throws {
        try withFakeApp { app in
            #expect(SavedFilesGuard.isApp(app))
            #expect(ModelScoreboardStore.appURL(isPreview: false, bundle: app) == ModelScoreboardStore.defaultURL)
            #expect(PromptLibraryStore.appURL(isPreview: false, bundle: app) == PromptLibraryStore.defaultURL)
            #expect(ModelScoreboardStore.defaultURL.lastPathComponent == "scoreboard.json")
            #expect(PromptLibraryStore.defaultURL.lastPathComponent == "prompts.json")
        }
    }

    @Test func theAppOnSampleDataGetsNoFile() throws {
        try withFakeApp { app in
            #expect(ModelScoreboardStore.appURL(isPreview: true, bundle: app) == nil)
            #expect(PromptLibraryStore.appURL(isPreview: true, bundle: app) == nil)
            let file = URL(fileURLWithPath: "/tmp/ensemble-guard/file.json")
            #expect(SavedFilesGuard.appFile(file, isPreview: false, bundle: app) == file)
            #expect(SavedFilesGuard.appFile(file, isPreview: true, bundle: app) == nil)
            #expect(SavedFilesGuard.appFile(file, isPreview: false) == nil, "not an app")
        }
    }

    @Test func sampleDataIsReadFromTheLaunchSwitches() {
        #expect(!SavedFilesGuard.usesSampleData(arguments: ["Ensemble"], environment: [:]))
        #expect(SavedFilesGuard.usesSampleData(arguments: ["Ensemble", "--preview"], environment: [:]))
        #expect(SavedFilesGuard.usesSampleData(arguments: ["Ensemble", "--render-snapshots", "/tmp/out"], environment: [:]))
        #expect(SavedFilesGuard.usesSampleData(arguments: ["Ensemble"], environment: ["ENSEMBLE_PREVIEW": "1"]))
        #expect(!SavedFilesGuard.usesSampleData(arguments: ["Ensemble"], environment: ["ENSEMBLE_PREVIEW": "0"]))
        #expect(!SavedFilesGuard.usesSampleData(arguments: ["Ensemble", "--zoom", "150"], environment: ["HOME": "/Users/me"]))
    }

    /// A store with no file still works, in memory (what a Compete room in a test now records into).
    @Test func aStoreWithoutAFileKeepsItsDataInMemory() {
        let board = ModelScoreboardStore(fileURL: nil)
        let model = (id: "mock/guard", name: "Guard")
        board.recordCompeteResult(winner: model, participants: [model])
        #expect(board.ranked.map(\.modelID) == ["mock/guard"])
        #expect(board.fileURL == nil)
        let library = PromptLibraryStore(fileURL: nil)
        #expect(library.add(title: "Guard prompt", body: "Body") != nil)
        #expect(library.customPrompts.map(\.title) == ["Guard prompt"])
        #expect(library.fileURL == nil)
    }
}
