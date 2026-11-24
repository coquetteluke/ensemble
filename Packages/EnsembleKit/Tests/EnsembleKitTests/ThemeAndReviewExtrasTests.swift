import Foundation
import Testing
@testable import EnsembleKit

@Suite struct ThemeAndReviewExtrasTests {
    @Test func everyThemePresetProducesDistinctPalettes() {
        let darks = ThemePreset.allCases.map { Theme.palette(dark: true, preset: $0) }
        let lights = ThemePreset.allCases.map { Theme.palette(dark: false, preset: $0) }
        #expect(darks.count == 5)
        #expect(lights.count == 5)
        #expect(darks.allSatisfy { $0.isDark })
        #expect(lights.allSatisfy { !$0.isDark })
        #expect(Set(ThemePreset.allCases.map(\.label)).count == 5)
    }

    #if os(macOS)
    @Test func workingTreeDiffSeparatesStagedAndUnstagedAndDiscardsSingleHunk() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ensemble-review-extras-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let repo = dir.resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: repo) }

        let trust = WorkspaceTrust(fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("ensemble-trust-extras-\(UUID().uuidString).json"))
        let service = GitReviewService(removeFile: { try FileManager.default.removeItem(at: $0) }, trust: trust)

        func git(_ args: [String]) throws {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            p.arguments = ["-C", repo.path] + args
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            try p.run()
            p.waitUntilExit()
            guard p.terminationStatus == 0 else {
                let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                throw GitError(command: args.joined(separator: " "), output: out, status: p.terminationStatus)
            }
        }

        try git(["init", "-q", "-b", "main"])
        try git(["config", "user.email", "test@example.com"])
        try git(["config", "user.name", "Test"])
        try git(["config", "commit.gpgsign", "false"])

        let original = (1...30).map { "line \($0)" }.joined(separator: "\n") + "\n"
        try original.write(to: repo.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        try "base\n".write(to: repo.appendingPathComponent("staged.txt"), atomically: true, encoding: .utf8)
        try git(["add", "-A"])
        try git(["commit", "-q", "-m", "init"])
        try trust.trust(repo.path)

        // Stage one file, leave two distant hunks unstaged in notes.txt, and add an untracked file.
        try "staged change\n".write(to: repo.appendingPathComponent("staged.txt"), atomically: true, encoding: .utf8)
        try git(["add", "staged.txt"])

        let twoHunks = (1...30).map { i -> String in
            if i == 2 { return "HUNK ONE" }
            if i == 28 { return "HUNK TWO" }
            return "line \(i)"
        }.joined(separator: "\n") + "\n"
        try twoHunks.write(to: repo.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        try "brand new\n".write(to: repo.appendingPathComponent("fresh.txt"), atomically: true, encoding: .utf8)

        let staged = try await service.diffWorkingTree(root: repo.path, staged: true)
        #expect(staged.map(\.path) == ["staged.txt"])

        let unstaged = try await service.diffWorkingTree(root: repo.path, staged: false)
        #expect(Set(unstaged.map(\.path)) == ["notes.txt", "fresh.txt"])

        let notes = try #require(unstaged.first { $0.path == "notes.txt" })
        #expect(notes.hunkActions.count == 2)
        let firstAction = try #require(notes.hunkActions[0])
        #expect(firstAction.kind == .stage)

        // Discard only the first hunk; the second hunk must remain untouched.
        try await service.discardHunk(firstAction, root: repo.path)
        let after = try String(contentsOf: repo.appendingPathComponent("notes.txt"), encoding: .utf8)
        #expect(after.contains("line 2"))
        #expect(!after.contains("HUNK ONE"))
        #expect(after.contains("HUNK TWO"))
    }
    #endif
}
