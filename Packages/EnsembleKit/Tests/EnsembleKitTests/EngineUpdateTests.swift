#if os(macOS)
import Foundation
import Network
import Synchronization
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
    /// With `serviceVersionFile`, `service restart` writes this copy's version there, the way a real restart brings
    /// up a service that runs the copy on disk (see `StandInService`).
    @discardableResult
    private func writeEngine(in directory: URL, version: String, log: URL? = nil, serviceVersionFile: URL? = nil) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let binary = directory.appendingPathComponent("opencode")
        var script = "#!/bin/sh\n"
        if let log { script += "echo \"$@\" >> '\(log.path)'\n" }
        if let serviceVersionFile {
            script += "if [ \"$1 $2\" = \"service restart\" ]; then printf '%s' '\(version)' > '\(serviceVersionFile.path)'; fi\n"
        }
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
        // The next check is an ordinary one. The fake service never comes up, so the restart left the status failed,
        // and a check after a failure asks the copy's version again (it may have been replaced) before starting.
        await manager.checkNow()
        #expect(calls(log) == ["--version", "service restart", "--version", "service start"])
    }

    // MARK: A service that is running

    /// A running stand-in service that reports `version`, and the service file that points at it.
    private func startService(in directory: URL, version: String) async throws -> (service: StandInService, file: URL, versionFile: URL) {
        let versionFile = directory.appendingPathComponent("service-version")
        try version.write(to: versionFile, atomically: true, encoding: .utf8)
        let service = try await StandInService.start(versionFile: versionFile)
        let file = directory.appendingPathComponent("service.json")
        try #"{"url":"http://127.0.0.1:\#(service.port)","pid":\#(getpid()),"password":"x"}"#
            .write(to: file, atomically: true, encoding: .utf8)
        return (service, file, versionFile)
    }

    private func restarts(_ log: URL) -> Int { calls(log).filter { $0 == "service restart" }.count }

    /// OpenCode was updated, but its service was started by the older copy: the manager says the service is too old
    /// (the copy on disk is not), never restarts it by itself, and a restart the person asks for brings up the newer
    /// one.
    @Test @MainActor func aServiceStartedByAnOlderCopyIsReportedAndRestartedWhenAsked() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = directory.appendingPathComponent("calls.log")
        let running = try await startService(in: directory, version: "2.2.1")
        defer { running.service.stop() }
        try writeEngine(in: directory, version: "9.9.9", log: log, serviceVersionFile: running.versionFile)
        let manager = EngineManager(serviceFileURL: running.file, searchPaths: [directory.path])
        manager.startupAttempts = 1
        let address = try #require(URL(string: "http://127.0.0.1:\(running.service.port)"))

        await manager.checkNow()
        #expect(manager.status == tooOld)
        #expect(manager.installedVersion == EngineVersion("9.9.9"))
        #expect(EngineUpdatePlan.plan(installedVersion: manager.installedVersion, searchPaths: [directory.path],
                                      ownFolder: directory.path) == .restartService)
        // Checking again, as the background loop does every few seconds, leaves the service running.
        await manager.checkNow()
        #expect(manager.status == tooOld)
        #expect(restarts(log) == 0)

        #expect(await manager.restartService())
        #expect(manager.status == .running(version: "9.9.9", url: address))
        #expect(restarts(log) == 1)
    }

    /// Restart the service pressed twice (a double click) is one restart. The second request finds a service
    /// Ensemble can use and leaves it alone; restarting again would take it down just after the window opened on it.
    @Test @MainActor func aSecondRestartRequestLeavesAWorkingServiceRunning() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = directory.appendingPathComponent("calls.log")
        let running = try await startService(in: directory, version: "2.2.1")
        defer { running.service.stop() }
        try writeEngine(in: directory, version: "9.9.9", log: log, serviceVersionFile: running.versionFile)
        let manager = EngineManager(serviceFileURL: running.file, searchPaths: [directory.path])
        manager.startupAttempts = 1
        let address = try #require(URL(string: "http://127.0.0.1:\(running.service.port)"))
        await manager.checkNow()
        #expect(manager.status == tooOld)

        // Two presses, the second before the first restart has finished.
        let first = Task { @MainActor in await manager.restartService() }
        let second = Task { @MainActor in await manager.restartService() }
        #expect(await first.value)
        #expect(await second.value)
        #expect(restarts(log) == 1)
        // And one more once it has finished.
        #expect(await manager.restartService())
        #expect(restarts(log) == 1)
        #expect(manager.status == .running(version: "9.9.9", url: address))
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

/// A stand-in for the OpenCode service on 127.0.0.1. It answers every request the way `GET /api/info` is answered,
/// with the version written in `versionFile` at that moment, so a stand-in `opencode service restart` that rewrites
/// the file looks like a restart that brought up a newer service.
private final class StandInService: Sendable {
    let port: UInt16
    private let listener: NWListener

    private init(listener: NWListener, port: UInt16) {
        self.listener = listener
        self.port = port
    }

    static func start(versionFile: URL) async throws -> StandInService {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "stand-in-opencode-service")
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            answer(connection, received: Data(), versionFile: versionFile)
        }
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let answered = Mutex(false)
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if answered.withLock({ done in defer { done = true }; return !done }) {
                        continuation.resume(returning: listener.port?.rawValue ?? 0)
                    }
                case .failed(let error):
                    if answered.withLock({ done in defer { done = true }; return !done }) {
                        continuation.resume(throwing: error)
                    }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        return StandInService(listener: listener, port: port)
    }

    func stop() { listener.cancel() }

    private static func answer(_ connection: NWConnection, received: Data, versionFile: URL) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { content, _, isComplete, error in
            var data = received
            if let content { data.append(content) }
            if data.range(of: Data("\r\n\r\n".utf8)) != nil {
                let version = ((try? String(contentsOf: versionFile, encoding: .utf8)) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let body = Data(#"{"version":"\#(version)"}"#.utf8)
                let head = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
            } else if isComplete || error != nil {
                connection.cancel()
            } else {
                answer(connection, received: data, versionFile: versionFile)
            }
        }
    }
}
#endif
