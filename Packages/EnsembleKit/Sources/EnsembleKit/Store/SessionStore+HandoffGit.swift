import Foundation

/// The git and failing-command part of a cross-engine handoff (`CrossEngineHandoff.gitAndFailureSections`): what the
/// folder looks like now, read from local state only, never from the engine that stopped.
extension SessionStore {
    /// Branch, `status --short`, `diff --stat` and the diff against HEAD of a session folder, or nil when the folder
    /// is not trusted, not in a git repository, or not on macOS. Runs through the hardened `GitRunner`, so nothing the
    /// repository configures starts. A diff over the handoff's cap is cut just past it, so the handoff falls back to
    /// the stat and the changed paths without holding the whole diff.
    func handoffGitSnapshot(directory: String) async -> HandoffGitSnapshot? {
        #if os(macOS)
        let git = worktrees.git
        guard git.trust.isTrusted(directory) else { return nil }
        let runner = git.runner
        let inside = await runner.run(["rev-parse", "--is-inside-work-tree"], in: directory)
        guard inside.succeeded, inside.line == "true" else { return nil }
        let hasHead = await runner.run(["rev-parse", "--verify", "--quiet", "HEAD"], in: directory).succeeded
        let base = hasHead ? ["HEAD"] : []
        async let branch = runner.run(["branch", "--show-current"], in: directory)
        async let status = runner.run(["status", "--short"], in: directory)
        async let stat = runner.run(["diff", "--no-color", "--no-ext-diff", "--stat"] + base, in: directory)
        async let diff = runner.run(["diff", "--no-color", "--no-ext-diff"] + base, in: directory)
        let (branchOut, statusOut, statOut, diffOut) = await (branch, status, stat, diff)
        guard statusOut.succeeded else { return nil }
        let cap = CrossEngineHandoff.defaultGitDiffMaxBytes
        var diffText = diffOut.succeeded ? diffOut.text : ""
        if diffText.utf8.count > cap {
            diffText = String(decoding: Data(diffText.utf8.prefix(cap + 1)), as: UTF8.self)
        }
        let name = branchOut.succeeded ? branchOut.line : ""
        return HandoffGitSnapshot(branch: name.isEmpty ? nil : name, statusShort: statusOut.text,
                                  diffStat: statOut.succeeded ? statOut.text : "", diff: diffText)
        #else
        return nil
        #endif
    }
}

extension CrossEngineHandoff {
    /// Puts `sections` inside the handoff preamble, before its closing marker, so `stripHandoff` still removes all of
    /// it from the user's bubble. With no transcript part, the sections get a preamble of their own.
    static func appending(_ sections: String, to handoff: String) -> String {
        guard !sections.isEmpty else { return handoff }
        let footer = "\n" + preambleFooter
        let own = preambleHeader + "\n" + sections + footer
        if handoff.isEmpty { return own }
        guard handoff.hasSuffix(footer) else { return handoff + "\n\n" + own }
        return String(handoff.dropLast(footer.count)) + "\n\n" + sections + footer
    }
}
