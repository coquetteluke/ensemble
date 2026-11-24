import Foundation

/// Compete (Best-of-N): every active agent builds the exact same task in parallel (each in its own git worktree
/// when the folder is a repo). Once all attempts finish, an optional judge compares them and recommends a winner;
/// the user picks which attempt to merge and keep.
extension RoomEngine {
    func competeAttemptIndex(_ agentID: UUID) -> Int? {
        state.compete?.attempts.firstIndex { $0.agentID == agentID }
    }

    func startCompete(task: String) async {
        let contestants = activeAgentIDs
        guard !contestants.isEmpty else {
            await pauseRoom(reason: "Every agent has reached its spending cap.", interrupt: false)
            return
        }
        let now = Date()
        let attempts = contestants.map { CompeteAttempt(agentID: $0, status: .working, startedAt: now) }
        let judge = activeLeadID
        update {
            $0.phase = .working
            $0.compete = CompeteState(task: task, attempts: attempts, judgeID: judge)
        }
        await prepareCompeteWorktrees()
        var messages: [(UUID, OutgoingMessage)] = []
        for attempt in state.compete?.attempts ?? [] {
            await allowCompeteWorktreeEdits(attempt.agentID)
            messages.append((attempt.agentID, OutgoingMessage(channel: .synthetic, text: competeWorkText(for: attempt, task: task), duty: .work)))
        }
        await deliverAll(messages)
    }

    private func prepareCompeteWorktrees() async {
        guard let git else {
            update { $0.git = GitContext(isRepository: false) }
            return
        }
        let dir = state.spec.directory
        guard await git.isRepository(dir) else {
            update { $0.git = GitContext(isRepository: false) }
            notice("This folder is not a git repository, so agents compare text approaches without separate worktrees.")
            return
        }
        let base: String
        do {
            base = try await git.currentBranch(repo: dir)
        } catch {
            update { $0.git = GitContext(isRepository: false) }
            notice("Could not read the current git branch (\(error.localizedDescription)), so agents work without separate worktrees.")
            return
        }
        update { $0.git = GitContext(isRepository: true, baseBranch: base) }
        for attempt in state.compete?.attempts ?? [] {
            let branch = branchName(for: attempt.agentID)
            do {
                let path = try await git.createWorktree(repo: dir, branch: branch)
                if let i = competeAttemptIndex(attempt.agentID) {
                    update {
                        $0.compete?.attempts[i].branch = branch
                        $0.compete?.attempts[i].worktreePath = path
                    }
                }
            } catch {
                notice("Could not create a worktree for \(name(attempt.agentID)) (\(error.localizedDescription)).")
            }
        }
    }

    private func allowCompeteWorktreeEdits(_ agentID: UUID) async {
        guard let i = competeAttemptIndex(agentID), let path = state.compete?.attempts[i].worktreePath,
              let sid = state.sessions[agentID], let access = api as? any EngineWorktreeAccess else { return }
        do {
            try await access.allowWorktreeEdits(sid, worktreePath: path)
        } catch {
            lastError = "Could not let \(name(agentID)) edit its worktree without asking: \(error.localizedDescription)"
        }
    }

    func competePieceDone(_ agentID: UUID, text: String) async {
        guard state.runMode == .compete, state.phase == .working, let i = competeAttemptIndex(agentID),
              state.compete?.attempts[i].status == .working else { return }
        let attempt = state.compete!.attempts[i]
        let files = await competeChangedFiles(for: attempt)
        let summary = Self.stripDoneKeyword(text)
        update {
            $0.compete?.attempts[i].status = .approved
            $0.compete?.attempts[i].changedFiles = files
            $0.compete?.attempts[i].summary = summary.isEmpty ? nil : summary
            $0.compete?.attempts[i].finishedAt = Date()
        }
        await checkCompeteComplete()
    }

    private func competeChangedFiles(for attempt: CompeteAttempt) async -> [String] {
        if let git, let path = attempt.worktreePath, let base = state.git?.baseBranch,
           let files = try? await git.changedFiles(worktree: path, base: base) {
            return files
        }
        if let sid = state.sessions[attempt.agentID], let changes = try? await api.changedFiles(sid) {
            return changes.map(\.path)
        }
        return []
    }

    func checkCompeteComplete() async {
        guard state.runMode == .compete, state.phase == .working, let compete = state.compete else { return }
        let stillWorking = compete.attempts.contains { $0.status == .working && isActive($0.agentID) }
        guard !stillWorking else { return }

        let finished = compete.attempts.filter { $0.status == .approved }
        guard !finished.isEmpty else {
            update { $0.phase = .finished }
            notice("No attempts finished.")
            return
        }

        if finished.count > 1, let judge = compete.judgeID, isActive(judge) {
            update { $0.phase = .comparing }
            await deliver(judge, OutgoingMessage(channel: .synthetic, text: competeCompareText(), duty: .compare))
        } else {
            update {
                $0.phase = .finished
                $0.pendingDecision = .pickWinner
            }
            notice("All attempts are in. Compare them and pick the winner.")
        }
    }

    func competeCompared(text: String) async {
        guard state.runMode == .compete, state.phase == .comparing else { return }
        let parsed = parseCompeteRecommendation(text)
        update {
            $0.compete?.recommendedWinnerID = parsed.winnerID
            $0.compete?.recommendationReason = parsed.reason
            $0.phase = .finished
            $0.pendingDecision = .pickWinner
        }
        if let winnerID = parsed.winnerID {
            notice("Judge recommends \(name(winnerID)). Pick the winner to apply it.")
        } else {
            notice("Comparison ready. Pick the winner to apply it.")
        }
    }

    /// Parses `RECOMMEND @Name: reason` from a judge's comparison reply.
    func parseCompeteRecommendation(_ text: String) -> (winnerID: UUID?, reason: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for line in trimmed.components(separatedBy: "\n") {
            let clean = line.trimmingCharacters(in: .whitespaces)
            let upper = clean.uppercased()
            if upper.hasPrefix("RECOMMEND") {
                let afterKeyword = String(clean.dropFirst("RECOMMEND".count)).trimmingCharacters(in: CharacterSet(charactersIn: " :@*_"))
                if let colon = afterKeyword.firstIndex(of: ":") {
                    let who = String(afterKeyword[..<colon]).trimmingCharacters(in: CharacterSet(charactersIn: " @*_"))
                    let reason = String(afterKeyword[afterKeyword.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                    if let id = agentID(named: who) {
                        return (id, reason.isEmpty ? trimmed : reason)
                    }
                } else {
                    let firstWord = afterKeyword.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
                    if let id = agentID(named: firstWord.trimmingCharacters(in: CharacterSet(charactersIn: ".,:;@*_"))) {
                        return (id, trimmed)
                    }
                }
            }
        }
        // Fallback: look for the first agent name mentioned.
        for agent in agents {
            if trimmed.localizedCaseInsensitiveContains(agent.name) {
                return (agent.id, trimmed)
            }
        }
        return (nil, trimmed)
    }

    /// Picks the winning attempt in a Compete room, merges its worktree branch into base if in git,
    /// marks losing attempts dropped, and records the win on the Model Scoreboard.
    public func pickCompeteWinner(_ winnerID: UUID, models: [ModelInfo] = []) async {
        guard state.runMode == .compete, var compete = state.compete,
              let winIndex = compete.attempts.firstIndex(where: { $0.agentID == winnerID }) else { return }

        let attempt = compete.attempts[winIndex]
        if let git, state.git?.isRepository == true, let base = state.git?.baseBranch,
           let branch = attempt.branch, let worktree = attempt.worktreePath {
            update {
                $0.phase = .merging
                $0.pendingDecision = nil
            }
            do {
                _ = try await git.commitAll(worktree: worktree, message: "Ensemble Compete: \(name(winnerID))")
                let result = try await git.merge(branch: branch, into: base, repo: state.spec.directory)
                if !result.merged {
                    update {
                        $0.phase = .finished
                        $0.pendingDecision = .mergeConflict(agentID: winnerID, files: result.conflicts)
                    }
                    notice("Merging \(name(winnerID))'s winning branch into \(base) stopped with conflicts.")
                    return
                }
            } catch {
                lastError = "Could not merge \(name(winnerID))'s branch: \(error.localizedDescription)"
                update {
                    $0.phase = .finished
                    $0.pendingDecision = .pickWinner
                }
                return
            }
            compete.attempts[winIndex].status = .merged
        } else {
            compete.attempts[winIndex].status = .merged
        }

        for idx in compete.attempts.indices where idx != winIndex {
            compete.attempts[idx].status = .dropped
        }
        compete.chosenWinnerID = winnerID
        update {
            $0.compete = compete
            $0.pendingDecision = nil
            $0.phase = .finished
        }

        if let winnerAgent = agent(winnerID) {
            let resolveName: (ModelRef) -> String = { ref in
                models.first(where: { $0.ref == ref })?.name ?? ref.id
            }
            let participants = compete.attempts.compactMap { a -> (String, String)? in
                guard let spec = agent(a.agentID) else { return nil }
                return (spec.model.description, resolveName(spec.model))
            }
            ModelScoreboardStore.shared.recordCompeteResult(
                winner: (winnerAgent.model.description, resolveName(winnerAgent.model)),
                participants: participants
            )
        }

        let suffix = (state.git?.isRepository == true && attempt.branch != nil)
            ? " and merged into \(state.git?.baseBranch ?? "the base branch")."
            : "."
        notice("Selected \(name(winnerID)) as the winner\(suffix)")
    }

    func competeContinueWithout(_ id: UUID, openDuties: [TurnPurpose]) async {
        if let i = competeAttemptIndex(id), state.compete?.attempts[i].status == .working {
            update { $0.compete?.attempts[i].status = .dropped }
        }
        if openDuties.contains(.compare) {
            update {
                $0.phase = .finished
                $0.pendingDecision = .pickWinner
            }
            notice("The judge reached its spending cap. Compare the attempts and pick the winner.")
            return
        }
        if state.phase == .working { await checkCompeteComplete() }
    }

    private static func stripDoneKeyword(_ text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
        if let last = lines.last, last.trimmingCharacters(in: CharacterSet(charactersIn: " *_`.!")).uppercased() == "DONE" {
            lines.removeLast()
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
