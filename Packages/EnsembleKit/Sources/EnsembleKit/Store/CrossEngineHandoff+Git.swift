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

    /// Deterministic SHA-256 hex digest of branch, status, and diff.
    /// Stable across app restarts so delta handoffs can detect whether git state changed since an engine last ran.
    public var fingerprint: String {
        CrossEngineHandoff.fingerprint(branch: branch, status: statusShort, diff: diff)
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
    /// Maximum UTF-8 byte size for the last failing command or error section.
    public static let defaultFailureMaxBytes = 4 * 1024
    /// Maximum UTF-8 byte size for the pinned "Original request" section.
    public static let defaultOriginalRequestMaxBytes = 4 * 1024
    /// Defensive UTF-8 byte cap for `status --short`, `diff --stat`, or changed-paths blocks.
    static let defaultGitMetadataMaxBytes = 4 * 1024

    private static let commandToolNames: Set<String> = [
        "bash", "shell", "sh", "zsh", "terminal", "run_command", "execute_command", "command", "exec"
    ]

    /// Deterministic SHA-256 hex digest of git branch, status, and diff.
    /// Used by delta handoffs to skip git sections only when nothing changed since an engine last ran.
    public static func fingerprint(branch: String?, status: String, diff: String) -> String {
        var hasher = SHA256()
        for part in [branch ?? "", status, diff] {
            hasher.update(data: Data(part.utf8))
            hasher.update(data: Data([0]))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Pinned "Original request" section built from the first non-empty user message in `items`, capped at
    /// `maxBytes` (4 KB UTF-8 by default), with secrets redacted and handoff markers neutralized.
    /// Returns an empty string when `items` contains no non-empty user prompt.
    public static func originalRequestSection(
        items: [TranscriptItem],
        maxBytes: Int = defaultOriginalRequestMaxBytes
    ) -> String {
        guard maxBytes > 0 else { return "" }
        for item in items {
            guard case .user(_, let text, _) = item else { continue }
            let clean = sanitize(normalizeNewlines(stripHandoff(from: text)))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { continue }
            let full = "Original request:\n\(clean)"
            return truncateHeadUTF8(full, maxBytes: maxBytes)
        }
        return ""
    }

    /// Pure formatter turning git output and transcript items into redacted, marker-neutralized handoff sections:
    /// optional pinned original request (4 KB), branch, `status --short`, `diff --stat`, diff up to `diffMaxBytes`
    /// (falling back to stat and paths above that), and the last failing command's final `failureTailLines` lines
    /// (plus any newer session error).
    ///
    /// Pass `git: nil` when not in a repository or when skipping unchanged git state on a delta handoff.
    /// Returns git and error sections even when there are no user or assistant transcript entries.
    /// Returns an empty string when none of the requested sections have content.
    public static func gitAndFailureSections(
        git: HandoffGitSnapshot?,
        items: [TranscriptItem],
        includeOriginalRequest: Bool = false,
        diffMaxBytes: Int = defaultGitDiffMaxBytes,
        failureTailLines: Int = defaultFailureTailLines,
        failureMaxBytes: Int = defaultFailureMaxBytes,
        originalRequestMaxBytes: Int = defaultOriginalRequestMaxBytes
    ) -> String {
        var sections: [String] = []

        if includeOriginalRequest {
            let original = originalRequestSection(items: items, maxBytes: max(0, originalRequestMaxBytes))
            if !original.isEmpty {
                sections.append(original)
            }
        }

        if let git {
            let gitBlock = formatGitSection(git, diffMaxBytes: max(0, diffMaxBytes))
            if !gitBlock.isEmpty {
                sections.append(gitBlock)
            }
        }

        if let failureBlock = formatLastFailureAndErrorSection(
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

    // MARK: - Last failing command and error formatting

    private static func formatLastFailureAndErrorSection(
        from items: [TranscriptItem],
        maxLines: Int,
        maxBytes: Int
    ) -> String? {
        let failedTool = findLastFailingTool(in: items)
        let lastError = findLastError(in: items)

        var blocks: [String] = []

        if let failed = failedTool {
            let tool = failed.tool
            let rawTitle = sanitize(normalizeNewlines(tool.title))
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let rawName = sanitize(tool.name)
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let label = rawTitle.isEmpty ? (rawName.isEmpty ? "command" : rawName) : rawTitle

            let header = "Last failing command: \(label)"
            if let rawOutput = tool.outputPreview {
                let normalized = normalizeNewlines(rawOutput)
                if !normalized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let tailBlock = formatTailOutput(normalized, maxLines: maxLines)
                    if maxBytes <= 0 {
                        blocks.append(header)
                    } else {
                        let bodyBudget = max(0, maxBytes - (header.utf8.count + 1))
                        let bounded = bodyBudget > 0 ? truncateTailUTF8(tailBlock, maxBytes: bodyBudget) : ""
                        blocks.append(bounded.isEmpty ? header : header + "\n" + bounded)
                    }
                } else {
                    blocks.append(header)
                }
            } else {
                blocks.append(header)
            }
        }

        // Include the last session error when there is no failed tool, or when the error happened after it.
        if let err = lastError, failedTool == nil || err.index > failedTool!.index {
            let tailBlock = formatTailOutput(err.message, maxLines: maxLines)
            let errorHeader = "Last error:"
            if maxBytes <= 0 {
                blocks.append(errorHeader)
            } else {
                let used = blocks.joined(separator: "\n\n").utf8.count + (blocks.isEmpty ? 0 : 2)
                let remaining = max(0, maxBytes - used)
                let bodyBudget = max(0, remaining - (errorHeader.utf8.count + 1))
                if bodyBudget > 0 {
                    blocks.append(errorHeader + "\n" + truncateTailUTF8(tailBlock, maxBytes: bodyBudget))
                } else if blocks.isEmpty {
                    blocks.append(truncateHeadUTF8(errorHeader + "\n" + tailBlock, maxBytes: maxBytes))
                }
            }
        }

        guard !blocks.isEmpty else { return nil }
        let combined = blocks.joined(separator: "\n\n")
        if maxBytes > 0, combined.utf8.count > maxBytes {
            return truncateTailUTF8(combined, maxBytes: maxBytes)
        }
        return combined
    }

    private static func formatTailOutput(_ normalized: String, maxLines: Int) -> String {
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
        return bodyLines.joined(separator: "\n")
    }

    /// Returns the slice strictly after the last `.user` item (or all of `items` when no `.user` item exists) so
    /// stale failures from earlier turns are not resurfaced after a clean newer turn.
    private static func latestTurnStartIndex(in items: [TranscriptItem]) -> Int {
        guard let lastUserIndex = items.lastIndex(where: {
            if case .user = $0 { return true }
            return false
        }) else {
            return items.startIndex
        }
        return items.index(after: lastUserIndex)
    }

    /// Prefers the last failed shell/command tool after the last `.user` item; falls back to the last failed tool
    /// of any kind in that same slice.
    private static func findLastFailingTool(in items: [TranscriptItem]) -> (index: Int, tool: ToolCallInfo)? {
        let start = latestTurnStartIndex(in: items)
        guard start < items.endIndex else { return nil }
        var fallbackFailed: (index: Int, tool: ToolCallInfo)?
        for index in stride(from: items.endIndex - 1, through: start, by: -1) {
            guard case .tool(let tool) = items[index], tool.status == .failed else { continue }
            if commandToolNames.contains(tool.name.lowercased()) {
                return (index, tool)
            }
            if fallbackFailed == nil {
                fallbackFailed = (index, tool)
            }
        }
        return fallbackFailed
    }

    /// Last non-empty session error after the last `.user` item (or across all items when no `.user` item exists).
    private static func findLastError(in items: [TranscriptItem]) -> (index: Int, message: String)? {
        let start = latestTurnStartIndex(in: items)
        guard start < items.endIndex else { return nil }
        for index in stride(from: items.endIndex - 1, through: start, by: -1) {
            guard case .error(_, let message) = items[index] else { continue }
            let normalized = normalizeNewlines(message).trimmingCharacters(in: .whitespacesAndNewlines)
            if !normalized.isEmpty {
                return (index, normalized)
            }
        }
        return nil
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
