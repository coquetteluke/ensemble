import Foundation

/// Whether this process may read and write the user's saved files under `~/Library/Application Support/Ensemble`.
///
/// Stores that are app-wide singletons (`ModelScoreboardStore.shared`, `PromptLibraryStore.shared`) are made the first
/// time something touches them, wherever that is: the app, a test runner, a snapshot render. They ask here, so only the
/// app itself, started normally, gets the real file. Everything else keeps its data in memory.
public enum SavedFilesGuard {
    /// True for the app itself: the main bundle is a `.app`. A test runner or a command line tool is not.
    public static func isApp(_ bundle: Bundle = .main) -> Bool {
        bundle.bundleURL.pathExtension == "app"
    }

    /// True when the app was started on sample data: `--preview`, `ENSEMBLE_PREVIEW=1`, or a snapshot render
    /// (`--render-snapshots`). The same switches the Mac app reads at launch.
    public static func usesSampleData(arguments: [String] = CommandLine.arguments,
                                      environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        arguments.contains("--preview") || arguments.contains("--render-snapshots") || environment["ENSEMBLE_PREVIEW"] == "1"
    }

    /// `url` when this process may use the user's saved files, else nil (the store then lives in memory).
    public static func appFile(_ url: URL, isPreview: Bool = usesSampleData(), bundle: Bundle = .main) -> URL? {
        guard !isPreview, isApp(bundle) else { return nil }
        return url
    }
}
