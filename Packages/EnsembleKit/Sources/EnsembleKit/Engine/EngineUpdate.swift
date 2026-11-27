#if os(macOS)
import Foundation

/// What gets a too-old engine working again, for the screen that reports it.
///
/// Ensemble installs its own OpenCode in `~/.opencode/bin` (`EngineInstaller`) and can replace that copy itself. A
/// copy in a folder that is searched earlier (Homebrew's, or one on `PATH`) would still be found first afterwards, so
/// those are updated the way they were installed. And when the copy on disk is already new enough, only the
/// background service is old: it keeps running the version that started it until it is restarted.
public enum EngineUpdatePlan: Equatable, Sendable {
    /// Ensemble downloads the newest OpenCode into its own folder, then restarts the service.
    case ensembleInstalls
    /// The copy in use is Homebrew's: `brew upgrade opencode`.
    case homebrew
    /// Another copy is found first; it is updated the way it was installed.
    case manual(path: String)
    /// The copy on disk is new enough. The running service is restarted so it runs that copy.
    case restartService

    public static let homebrewCommand = "brew upgrade opencode"

    /// - Parameters:
    ///   - installedVersion: what `opencode --version` reported for the copy in use, nil when it could not be read.
    ///   - searchPaths: the folders searched for `opencode`, in order (the same list `EngineManager` uses).
    ///   - ownFolder: where `EngineInstaller` puts OpenCode.
    public static func plan(installedVersion: EngineVersion?,
                            minimum: EngineVersion = .minimum,
                            searchPaths: [String] = EngineSetup.engineSearchPaths(),
                            ownFolder: String = EngineInstaller.defaultDestination().path) -> EngineUpdatePlan {
        if let installedVersion, installedVersion >= minimum { return .restartService }
        let own = URL(fileURLWithPath: ownFolder).standardizedFileURL.path
        for directory in searchPaths {
            let folder = URL(fileURLWithPath: directory).standardizedFileURL
            // From its own folder on, a copy Ensemble installs is the first one found.
            if folder.path == own { return .ensembleInstalls }
            let candidate = folder.appendingPathComponent("opencode")
            guard FileManager.default.isExecutableFile(atPath: candidate.path) else { continue }
            // Homebrew links a formula's programs from its Cellar.
            if candidate.resolvingSymlinksInPath().path.contains("/Cellar/") { return .homebrew }
            return .manual(path: candidate.path)
        }
        return .ensembleInstalls
    }
}
#endif
