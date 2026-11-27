import Foundation

/// The files waiting in the message box to go out with the next message.
public enum ComposerAttachments {
    /// `files` with `new` added at the end. Only files on this Mac are taken, and a file that is already attached
    /// is not added a second time (the same file reached by another spelling of its path counts as attached).
    public static func adding(_ new: [URL], to files: [URL]) -> [URL] {
        var result = files
        var present = Set(files.map(key))
        for url in new where url.isFileURL && present.insert(key(url)).inserted {
            result.append(url)
        }
        return result
    }

    /// True when `file` is among `files`.
    public static func contains(_ file: URL, in files: [URL]) -> Bool {
        let wanted = key(file)
        return files.contains { key($0) == wanted }
    }

    /// `files` without `removed`.
    public static func removing(_ removed: [URL], from files: [URL]) -> [URL] {
        let gone = Set(removed.map(key))
        return files.filter { !gone.contains(key($0)) }
    }

    private static func key(_ url: URL) -> String { url.standardizedFileURL.path }
}
