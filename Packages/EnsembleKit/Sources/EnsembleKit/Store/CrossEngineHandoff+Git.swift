import CryptoKit
import Foundation

/// Pure git text snapshot passed into `CrossEngineHandoff.gitAndFailureSections`.
public struct HandoffGitSnapshot: Equatable, Hashable, Sendable {
    public var branch: String?
    public var statusShort: String
    public var diffStat: String
    public var diff: String

    public init(
        branch: String? = nil,
        statusShort: String = "",
        diffStat: String = "",
        diff: String = ""
    ) {
        self.branch = branch
        self.statusShort = statusShort
        self.diffStat = diffStat
        self.diff = diff
    }

    /// Deterministic SHA-256 hex digest of branch, status, diff stat, and diff.
    /// Stable across app restarts so delta handoffs can detect whether git state changed since an engine last ran.
    public var fingerprint: String {
        var hasher = SHA256()
        for part in [branch ?? "", statusShort, diffStat, diff] {
            hasher.update(data: Data(part.utf8))
            hasher.update(data: Data([0]))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Deduplicated modified file paths parsed from `statusShort` and `diffStat`.
    public var modifiedPaths: [String] {
        Self.parseModifiedPaths(statusShort: statusShort, diffStat: diffStat)
    }

    static func parseModifiedPaths(statusShort: String, diffStat: String) -> [String] {
        var seen: Set<String> = []
        var paths: [String] = []

        func add(_ raw: String) {
            var cleaned = raw
                .replacingOccurrences(of: "\r", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if cleaned.count >= 2, cleaned.hasPrefix("\""), cleaned.hasSuffix("\"") {
                cleaned = String(cleaned.dropFirst().dropLast())
            }
            guard !cleaned.isEmpty, seen.insert(cleaned).inserted else { return }
            paths.append(cleaned)
        }

        for rawLine in statusShort.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(rawLine)
            let remainder: String
            if line.count >= 3, line.dropFirst(2).first == " " {
                remainder = String(line.dropFirst(3))
            } else {
                remainder = line.trimmingCharacters(in: .whitespaces)
            }
            if let arrow = remainder.range(of: " -> ") {
                add(String(remainder[arrow.upperBound...]))
            } else {
                add(remainder)
            }
        }

        for rawLine in diffStat.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(rawLine)
            guard let pipe = line.firstIndex(of: "|") else { continue }
            add(String(line[..<pipe]))
        }

        return paths
    }
}

extension CrossEngineHandoff {
    /// Maximum UTF-8 byte size for the raw git diff before falling back to `diff --stat` and changed paths only.
    public static let defaultGitDiffMaxBytes = 24 * 1024
    /// Maximum trailing lines kept from the last failing command's output.
    public static let defaultFailureTailLines = 60
    /// Maximum UTF-8 byte size for the last failing command's output block.
    public static let defaultFailureMaxBytes = 4 * 1024
    /// Defensive UTF-8 byte cap for `status --short`, `diff --stat`, or changed-paths blocks.
    static let defaultGitMetadataMaxBytes = 8 * 1024

    private static let commandToolNames: Set<String> = [
        "bash", "shell", "sh", "zsh", "terminal", "run_command", "execute_command", "command", "exec"
    ]

    /// Pure formatter turning git output and transcript items into redacted, marker-neutralized handoff sections:
    /// branch, `status --short`, `diff --stat`, diff up to `diffMaxBytes` (falling back to stat and paths above
    /// that), and the last failing command's final `failureTailLines` lines.
    ///
    /// Pass `git: nil` when not in a repository or when skipping unchanged git state on a delta handoff.
    /// Returns an empty string when neither git state nor a failing command is present.
    public static func gitAndFailureSections(
        git: HandoffGitSnapshot?,
        items: [TranscriptItem],
        diffMaxBytes: Int = defaultGitDiffMaxBytes,
        failureTailLines: Int = defaultFailureTailLines,
        failureMaxBytes: Int = defaultFailureMaxBytes
    ) -> String {
        var sections: [String] = []

        if let git {
            let gitBlock = formatGitSection(git, diffMaxBytes: max(0, diffMaxBytes))
            if !gitBlock.isEmpty {
                sections.append(gitBlock)
            }
        }

        if let failureBlock = formatLastFailingCommandSection(
            from: items,
            maxLines: max(1, failureTailLines),
            maxBytes: max(0, failureMaxBytes)
        ) {
            sections.append(failureBlock)
        }

        return sections.joined(separator: "\n\n")
    }

    // MARK: - Git formatting

    private static func formatGitSection(_ git: HandoffGitSnapshot, diffMaxBytes: Int) -> String {
        let sanitizedBranch = git.branch.map {
            sanitize($0)
                .replacingOccurrences(of: "\r", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let branchLabel = (sanitizedBranch?.isEmpty == false) ? sanitizedBranch! : "(detached HEAD)"

        let sanitizedStatus = sanitize(normalizeNewlines(git.statusShort)).trimmingCharacters(in: .newlines)
        let hasStatus = !sanitizedStatus.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        let sanitizedStat = sanitize(normalizeNewlines(git.diffStat)).trimmingCharacters(in: .newlines)
        let hasStat = !sanitizedStat.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        let normalizedDiff = normalizeNewlines(git.diff).trimmingCharacters(in: .newlines)
        let hasDiff = !normalizedDiff.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        var parts: [String] = ["Git branch: \(branchLabel)"]

        if hasStatus {
            let boundedStatus = truncateHeadUTF8(sanitizedStatus, maxBytes: defaultGitMetadataMaxBytes)
            parts.append("Git status:\n\(boundedStatus)")
        } else {
            parts.append("Git status: clean")
        }

        if hasStat {
            let boundedStat = truncateHeadUTF8(sanitizedStat, maxBytes: defaultGitMetadataMaxBytes)
            parts.append("Git diff stat:\n\(boundedStat)")
        }

        if hasDiff {
            var includedDiff: String?
            if normalizedDiff.utf8.count <= diffMaxBytes {
                let sanitizedDiff = sanitize(normalizedDiff).trimmingCharacters(in: .newlines)
                if sanitizedDiff.utf8.count <= diffMaxBytes {
                    includedDiff = sanitizedDiff
                }
            }

            if let includedDiff {
                parts.append("Git diff:\n\(includedDiff)")
            } else {
                let paths = git.modifiedPaths
                    .map { sanitize($0).replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                if !paths.isEmpty {
                    let pathList = paths.map { "- \($0)" }.joined(separator: "\n")
                    let boundedPaths = truncateHeadUTF8(pathList, maxBytes: defaultGitMetadataMaxBytes)
                    parts.append("Changed files:\n\(boundedPaths)")
                }
                let kbLimit = diffMaxBytes / 1024
                let limitLabel = (diffMaxBytes % 1024 == 0 && kbLimit > 0) ? "\(kbLimit) KB" : "\(diffMaxBytes) bytes"
                parts.append("Git diff omitted (exceeded \(limitLabel); inspect changed files directly on disk).")
            }
        }

        return parts.joined(separator: "\n\n")
    }

    // MARK: - Last failing command formatting

    private static func formatLastFailingCommandSection(
        from items: [TranscriptItem],
        maxLines: Int,
        maxBytes: Int
    ) -> String? {
        guard let tool = findLastFailingTool(in: items) else { return nil }

        let rawTitle = sanitize(normalizeNewlines(tool.title))
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rawName = sanitize(tool.name)
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let label = rawTitle.isEmpty ? (rawName.isEmpty ? "command" : rawName) : rawTitle

        let header = "Last failing command: \(label)"
        guard let rawOutput = tool.outputPreview else { return header }

        let normalized = normalizeNewlines(rawOutput)
        guard !normalized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return header
        }

        // Keep an extra lookback window before redacting so multi-line PEM blocks straddling the cutoff are still
        // caught while avoiding scanning thousands of discarded earlier log lines.
        let window = lastLines(normalized, maxLines: maxLines + 50)
        let sanitizedWindow = sanitize(window.text)
        let tail = lastLines(sanitizedWindow, maxLines: maxLines)
        let totalOmitted = window.omittedCount + tail.omittedCount
        var bodyLines: [String] = []
        if totalOmitted > 0 {
            bodyLines.append("[\(totalOmitted) earlier lines omitted; showing final \(maxLines) lines]")
        }
        bodyLines.append(tail.text)
        let body = bodyLines.joined(separator: "\n")

        if maxBytes <= 0 {
            return header
        }

        let boundedBody = truncateTailUTF8(body, maxBytes: maxBytes)
        return header + "\n" + boundedBody
    }

    /// Prefers the last failed shell/command tool; falls back to the last failed tool of any kind.
    private static func findLastFailingTool(in items: [TranscriptItem]) -> ToolCallInfo? {
        var fallbackFailed: ToolCallInfo?
        for item in items.reversed() {
            guard case .tool(let tool) = item, tool.status == .failed else { continue }
            if commandToolNames.contains(tool.name.lowercased()) {
                return tool
            }
            if fallbackFailed == nil {
                fallbackFailed = tool
            }
        }
        return fallbackFailed
    }

    // MARK: - Helpers

    private static func sanitize(_ text: String) -> String {
        neutralizeMarkers(redact(text))
    }

    private static func normalizeNewlines(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    private static func lastLines(_ text: String, maxLines: Int) -> (text: String, omittedCount: Int) {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" {
            lines.removeLast()
        }
        guard lines.count > maxLines else {
            return (lines.joined(separator: "\n"), 0)
        }
        let omitted = lines.count - maxLines
        return (lines.suffix(maxLines).joined(separator: "\n"), omitted)
    }

    private static func truncateHeadUTF8(
        _ text: String,
        maxBytes: Int,
        marker: String = "\n[truncated]"
    ) -> String {
        guard maxBytes > 0 else { return "" }
        if text.utf8.count <= maxBytes { return text }
        if marker.utf8.count >= maxBytes {
            return utf8Prefix(marker, maxBytes: maxBytes)
        }
        return utf8Prefix(text, maxBytes: maxBytes - marker.utf8.count) + marker
    }

    private static func truncateTailUTF8(
        _ text: String,
        maxBytes: Int,
        marker: String = "[truncated]\n"
    ) -> String {
        guard maxBytes > 0 else { return "" }
        if text.utf8.count <= maxBytes { return text }
        if marker.utf8.count >= maxBytes {
            return utf8Prefix(marker, maxBytes: maxBytes)
        }
        return marker + utf8Suffix(text, maxBytes: maxBytes - marker.utf8.count)
    }

    private static func utf8Prefix(_ text: String, maxBytes: Int) -> String {
        var result = ""
        var used = 0
        for ch in text {
            let count = ch.utf8.count
            if used + count > maxBytes { break }
            result.append(ch)
            used += count
        }
        return result
    }

    private static func utf8Suffix(_ text: String, maxBytes: Int) -> String {
        var chars: [Character] = []
        var used = 0
        for ch in text.reversed() {
            let count = ch.utf8.count
            if used + count > maxBytes { break }
            chars.append(ch)
            used += count
        }
        return String(chars.reversed())
    }
}
