import Foundation
#if os(macOS)
import AppKit
#endif

/// What `LocalModelsCenter` needs from the Mac around it: whether a runtime's files are there, and starting it.
/// The app passes `SystemLocalRuntimeLauncher`; tests pass a fake, so a test never looks at this Mac or starts anything.
public protocol LocalRuntimeLauncher: Sendable {
    /// True when a file or an app is at `path`. A leading `~` is the home folder.
    func exists(_ path: String) -> Bool
    /// Starts a runtime one way. It returns once the runtime was asked to start; whether it then answers is for the
    /// caller to check.
    func start(_ method: LocalRuntime.Start) async throws
}

/// Why a runtime could not be started.
public enum LocalRuntimeStartError: Error, LocalizedError, Equatable, Sendable {
    /// The command could not be run at all.
    case couldNotRun(path: String)
    /// The command ran and failed. `output` is the end of what it printed.
    case failed(path: String, status: Int32, output: String)
    /// This device cannot start programs.
    case notSupported

    public var errorDescription: String? {
        switch self {
        case .couldNotRun(let path):
            "Could not run \(path)."
        case .failed(let path, let status, let output):
            output.isEmpty ? "\(path) ended with status \(status)." : "\(path) ended with status \(status): \(output)"
        case .notSupported:
            "Programs cannot be started from this device."
        }
    }
}

#if os(macOS)
/// Starts runtimes on this Mac for real.
public struct SystemLocalRuntimeLauncher: LocalRuntimeLauncher {
    /// How long a command that starts a server may take, in seconds.
    public var commandTimeout: TimeInterval
    var home: String

    public init(commandTimeout: TimeInterval = 30) {
        self.commandTimeout = commandTimeout
        self.home = NSHomeDirectory()
    }

    /// `path` with a leading `~` replaced by the home folder.
    func expanded(_ path: String) -> String {
        if path == "~" { return home }
        if path.hasPrefix("~/") { return home + path.dropFirst(1) }
        return path
    }

    public func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: expanded(path))
    }

    public func start(_ method: LocalRuntime.Start) async throws {
        switch method {
        case .openApp(let path):
            let url = URL(fileURLWithPath: expanded(path))
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                // Hidden and in the background: the user asked for the server, not for the app's window.
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = false
                configuration.hides = true
                configuration.addsToRecentItems = false
                NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                }
            }

        case .command(let path, let arguments):
            let file = expanded(path)
            guard let result = await EngineManager.run(URL(fileURLWithPath: file), arguments, timeout: commandTimeout) else {
                throw LocalRuntimeStartError.couldNotRun(path: path)
            }
            guard result.status == 0 else {
                let lines = result.output.split(whereSeparator: \.isNewline).suffix(3).joined(separator: " ")
                throw LocalRuntimeStartError.failed(path: path, status: result.status, output: String(lines.prefix(300)))
            }

        case .server(let path, let arguments):
            // The command is the server: it is started and left running, also after Ensemble quits.
            let process = Process()
            process.executableURL = URL(fileURLWithPath: expanded(path))
            process.arguments = arguments
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
            } catch {
                throw LocalRuntimeStartError.couldNotRun(path: path)
            }
        }
    }
}
#endif
