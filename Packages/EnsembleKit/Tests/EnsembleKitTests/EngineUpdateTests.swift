#if os(macOS)
import Foundation
import Testing
@testable import EnsembleKit

/// Getting from "OpenCode is too old" back to a running engine: which way the copy in use is updated, and that the
/// manager notices the update and restarts the service only when asked.
@Suite struct EngineUpdateTests {
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ensemble-engine-update-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A stand-in `opencode` that reports `version` and, when given a log, writes down what it was asked to do.
    @discardableResult
    private func writeEngine(in directory: URL, version: String, log: URL? = nil) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let binary = directory.appendingPathComponent("opencode")
        var script = "#!/bin/sh\n"
        if let log { script += "echo \"$@\" >> '\(log.path)'\n" }
        script += "echo opencode v\(version)\n"
        try script.write(to: binary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        return binary
    }

    private func calls(_ log: URL) -> [String] {
        ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    private var tooOld: EngineStatus { .tooOld(found: "2.2.1", required: EnsembleKit.minimumEngineVersion) }

    // MARK: Which way to update

    @Test func aCopyThatIsNewEnoughOnlyNeedsTheServiceRestarted() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let own = directory.appendingPathComponent("own")
        try writeEngine(in: own, version: "9.9.9")
        #expect(EngineUpdatePlan.plan(installedVersion: EngineVersion("9.9.9"), searchPaths: [own.path], ownFolder: own.path)
                == .restartService)
        // Exactly the oldest version Ensemble works with is new enough.
        #expect(EngineUpdatePlan.plan(installedVersion: .minimum, searchPaths: [own.path], ownFolder: own.path) == .restartService)
        #expect(EngineUpdatePlan.plan(installedVersion: EngineVersion("2.2.1"), searchPaths: [own.path], ownFolder: own.path)
                == .ensembleInstalls)
    }

    @Test func ensembleUpdatesTheCopyInItsOwnFolder() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let empty = directory.appendingPathComponent("empty")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        let own = directory.appendingPathComponent("own")
        try writeEngine(in: own, version: "2.2.1")
        #expect(EngineUpdatePlan.plan(installedVersion: EngineVersion("2.2.1"), searchPaths: [empty.path, own.path],
                                      ownFolder: own.path) == .ensembleInstalls)
        // Also when the version could not be read.
        #expect(EngineUpdatePlan.plan(installedVersion: nil, searchPaths: [empty.path, own.path], ownFolder: own.path)
                == .ensembleInstalls)
    }

    /// A copy in a folder searched after Ensemble's own is replaced by installing into the own folder.
    @Test func ensembleUpdatesWhenTheOldCopyIsSearchedAfterItsOwnFolder() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let own = directory.appendingPathComponent("own")
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        let later = directory.appendingPathComponent("later")
        try writeEngine(in: later, version: "2.2.1")
        #expect(EngineUpdatePlan.plan(installedVersion: EngineVersion("2.2.1"), searchPaths: [own.path, later.path],
                                      ownFolder: own.path) == .ensembleInstalls)
    }

    @Test func aHomebrewCopyFoundFirstIsUpdatedWithHomebrew() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        // Homebrew's layout: the program lives in the Cellar and is linked from bin.
        let cellar = directory.appendingPathComponent("prefix/Cellar/opencode/2.2.1/bin")
        let program = try writeEngine(in: cellar, version: "2.2.1")
        let bin = directory.appendingPathComponent("prefix/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: bin.appendingPathComponent("opencode"), withDestinationURL: program)
        let own = directory.appendingPathComponent("own")
        try writeEngine(in: own, version: "2.2.1")
        #expect(EngineUpdatePlan.plan(installedVersion: EngineVersion("2.2.1"), searchPaths: [bin.path, own.path],
                                      ownFolder: own.path) == .homebrew)
        #expect(EngineUpdatePlan.plan(installedVersion: nil, searchPaths: [bin.path, own.path], ownFolder: own.path) == .homebrew)
    }

    @Test func anotherCopyFoundFirstIsNamedSoItCanBeUpdatedByHand() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let other = directory.appendingPathComponent("other")
        try writeEngine(in: other, version: "2.2.1")
        let own = directory.appendingPathComponent("own")
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        let expected = URL(fileURLWithPath: other.path).standardizedFileURL.appendingPathComponent("opencode").path
        #expect(EngineUpdatePlan.plan(installedVersion: EngineVersion("2.2.1"), searchPaths: [other.path, own.path],
                                      ownFolder: own.path) == .manual(path: expected))
    }

    // MARK: The manager after an update

    @Test @MainActor func aTooOldEngineIsAskedItsVersionAgainOnTheNextCheck() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = directory.appendingPathComponent("calls.log")
        try writeEngine(in: directory, version: "2.2.1", log: log)
        let manager = EngineManager(serviceFileURL: directory.appendingPathComponent("service.json"), searchPaths: [directory.path])
        manager.startupAttempts = 1
        #expect(await manager.checkNow() == false)
        #expect(manager.status == tooOld)

        // The person updates OpenCode and presses Check again. No service answers in this test, so the check ends
        // at "did not start", which is past the version check.
        try writeEngine(in: directory, version: "9.9.9", log: log)
        #expect(await manager.checkNow() == false)
        #expect(manager.installedVersion == EngineVersion("9.9.9"))
        #expect(manager.status != tooOld)
        #expect(calls(log) == ["--version", "--version", "service start"])
    }

    @Test @MainActor func restartingTheServiceAsksOpenCodeToRestartOnce() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = directory.appendingPathComponent("calls.log")
        try writeEngine(in: directory, version: "9.9.9", log: log)
        let manager = EngineManager(serviceFileURL: directory.appendingPathComponent("service.json"), searchPaths: [directory.path])
        manager.startupAttempts = 1
        await manager.restartService()
        #expect(calls(log) == ["--version", "service restart"])
        // The next check is an ordinary one.
        await manager.checkNow()
        #expect(calls(log) == ["--version", "service restart", "service start"])
    }

    @Test @MainActor func updatingThenRestartingRunsTheNewCopy() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = directory.appendingPathComponent("calls.log")
        try writeEngine(in: directory, version: "2.2.1", log: log)
        let manager = EngineManager(serviceFileURL: directory.appendingPathComponent("service.json"), searchPaths: [directory.path])
        manager.startupAttempts = 1
        await manager.checkNow()
        #expect(manager.status == tooOld)
        try writeEngine(in: directory, version: "9.9.9", log: log)
        await manager.restartService()
        #expect(manager.installedVersion == EngineVersion("9.9.9"))
        #expect(calls(log) == ["--version", "--version", "service restart"])
    }

    /// A restart is something the person asked for at that moment. One asked for while the copy on disk was still
    /// too old must not happen by itself minutes later, when a background check finds the copy updated.
    @Test @MainActor func aRestartThatCouldNotHappenIsNotKeptForLater() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = directory.appendingPathComponent("calls.log")
        try writeEngine(in: directory, version: "2.2.1", log: log)
        let manager = EngineManager(serviceFileURL: directory.appendingPathComponent("service.json"), searchPaths: [directory.path])
        manager.startupAttempts = 1
        await manager.restartService()
        #expect(manager.status == tooOld)
        try writeEngine(in: directory, version: "9.9.9", log: log)
        await manager.checkNow()
        #expect(calls(log) == ["--version", "--version", "service start"])
    }
}
#endif
