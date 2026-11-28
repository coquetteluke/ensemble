import Foundation

/// What happened when a model was picked for a session (`SessionStore.changeModel`).
public enum ModelChangeResult: Equatable, Sendable {
    /// The session runs the new model now.
    case switched
    /// The model runs on another engine and the session was empty: it was started over on that engine, in the same
    /// folder and permission mode, and the empty one was deleted. The caller moves its draft to `to`.
    case restarted(from: String, to: String)
    /// The model change was staged and will take effect on the next sent message.
    case stagedForNextMessage(ModelRef)
    /// Kept for source compatibility.
    case needsNewSession(EngineChange)
    /// The switch failed (`lastError` says why).
    case failed
}

/// What happened when the user picked a model for a session (`SessionStore.requestModelChange`).
public enum ModelChangeRequest: Equatable, Sendable {
    /// Nothing stood in the way: `changeModel` ran, with this result.
    case changed(ModelChangeResult)
    /// The model cannot do something this session needs (`ModelFit`), so nothing changed. The warning waits in
    /// `pendingModelSwitch(for:)` until `confirmModelChange` or `cancelModelChange`.
    case warned(PendingModelSwitch)
}

extension SessionStore {
    // MARK: Picking a model by hand, with the fit check first

    /// The model switch waiting for an answer to its warning in this session, if any.
    public func pendingModelSwitch(for sessionID: String) -> PendingModelSwitch? {
        modelChoices.pendingSwitches[primarySessionID(for: sessionID)]
    }

    /// The user picked `model` for a session whose next message has `files` attached. When the model cannot use
    /// tools, cannot read an attached picture, or has a window smaller than the conversation, nothing is changed and
    /// the warning is kept for the caller to show. Otherwise this is `changeModel`.
    public func requestModelChange(_ model: ModelRef, for sessionID: String, files: [URL] = []) async -> ModelChangeRequest {
        let primaryID = primarySessionID(for: sessionID)
        modelChoices.pendingSwitches[primaryID] = nil
        let warnings = fitWarnings(forSwitching: primaryID, to: model, files: files)
        guard warnings.isEmpty else {
            let pending = PendingModelSwitch(sessionID: primaryID, model: model, warnings: warnings)
            modelChoices.pendingSwitches[primaryID] = pending
            return .warned(pending)
        }
        return .changed(await changeModel(model, for: primaryID))
    }

    /// "Switch anyway": makes the switch a warning held back. The same warnings are not shown again for that model
    /// in this session. Nil when no switch was waiting.
    public func confirmModelChange(for sessionID: String, files: [URL] = []) async -> ModelChangeResult? {
        let primaryID = primarySessionID(for: sessionID)
        guard let pending = modelChoices.pendingSwitches.removeValue(forKey: primaryID) else { return nil }
        acknowledgeFit(pending.warnings, in: primaryID, files: files)
        return await changeModel(pending.model, for: primaryID)
    }

    /// Drops the model switch a warning held back. The session keeps its model.
    public func cancelModelChange(for sessionID: String) {
        modelChoices.pendingSwitches[primarySessionID(for: sessionID)] = nil
    }

    // MARK: Changing the model
    /// The model staged to take effect on the next message for `sessionID`, if any.
    public func stagedModel(for sessionID: String) -> ModelRef? {
        pendingNextModel[primarySessionID(for: sessionID)]
    }

    /// The model shown for `session`: the staged next-message model when present, otherwise its active model.
    public func effectiveModel(for session: SessionModel) -> ModelRef? {
        pendingNextModel[session.id] ?? session.info.model
    }

    /// Cancels any staged next-message model switch for `sessionID`.
    public func clearStagedModel(for sessionID: String) {
        pendingNextModel[primarySessionID(for: sessionID)] = nil
    }

    /// Picks a model for a session.
    /// - Empty sessions switching across engines restart cleanly on the target engine (`.restarted`).
    /// - Same-engine idle sessions without an active switch switch immediately (`.switched`).
    /// - Working same-engine sessions and cross-engine sessions with history stage the model for the next message
    ///   (`.stagedForNextMessage`). Picking the active model again clears any staged switch.
    /// Every caller is a pick by the user (the menu, Continue on, the pace hint, the phone): the reason the app had for
    /// the old model no longer applies, and what was kept for an empty session goes to the session that replaces it.
    public func changeModel(_ model: ModelRef, for sessionID: String) async -> ModelChangeResult {
        let primaryID = byID[sessionID]?.id ?? sessionID
        let result = await applyModelChange(model, for: sessionID)
        switch result {
        case .switched, .stagedForNextMessage: modelChoices.pickReasons[primaryID] = nil
        case .restarted(let from, let to): modelChoices.move(from: from, to: to)
        case .needsNewSession, .failed: break
        }
        return result
    }

    private func applyModelChange(_ model: ModelRef, for sessionID: String) async -> ModelChangeResult {
        guard let session = byID[sessionID] else { return .failed }
        let primaryID = session.id
        guard !restartingSessionIDs.contains(primaryID) else { return .failed }
        let activeBackingID = backingSessionID(for: primaryID)
        let check = engine as? any EngineModelChangeCheck
        let change = await check?.engineChange(forSession: activeBackingID, to: model)
        guard !restartingSessionIDs.contains(primaryID) else { return .failed }

        if change != nil {
            restartingSessionIDs.insert(primaryID)
            defer { restartingSessionIDs.remove(primaryID) }
            if await canStartOver(session) {
                let wasSelected = selectedSessionID == primaryID
                // `newSession` selects the replacement; what was on screen is put back where the window should not move.
                let previousSelection = selectedSessionID
                func restorePreviousSelection() {
                    if previousSelection.map({ byID[$0] != nil }) ?? true { select(previousSelection) }
                }
                do {
                    let worktree = worktree(for: primaryID)
                    let replacement = try await newSession(directory: session.directory, model: model, permissionMode: session.permissionMode)
                    let stillUnused = byID[primaryID] === session
                        && Self.holdsNoMessages(session)
                        && !session.isWorking
                        && session.pendingPermissions.isEmpty
                        && queue(for: primaryID).isEmpty
                        && !deliveringSessionIDs.contains(primaryID)
                        && !threadLinks.hasLinks(for: primaryID)
                    if !stillUnused {
                        await delete(replacement.id)
                        restorePreviousSelection()
                        guard byID[primaryID] === session else { return .failed }
                        pendingNextModel[primaryID] = model
                        return .stagedForNextMessage(model)
                    }
                    if var worktree {
                        // The copy goes with the session that replaces the empty one.
                        worktree.sessionID = replacement.id
                        worktrees.upsert(worktree)
                    }
                    if let extra = extraFolders[primaryID] { extraFolders[replacement.id] = extra }
                    pendingNextModel[primaryID] = nil
                    await delete(primaryID)
                    // Changed while another session was on screen (from the iPhone, say): that one stays on screen.
                    if !wasSelected { restorePreviousSelection() }
                    return .restarted(from: primaryID, to: replacement.id)
                } catch {
                    if !askToTrust(after: error, model: model, retry: .changeModel(sessionID: primaryID, model: model)) {
                        lastError = "Could not start a session with \(modelName(model)): \(error.localizedDescription)"
                    }
                    return .failed
                }
            }
        }

        // Picking the model already active on the current backing session cancels any staged switch.
        if change == nil, session.info.model == model {
            pendingNextModel[primaryID] = nil
            return .switched
        }

        // Same engine as the active backing session while idle switches immediately.
        if change == nil, !session.isWorking {
            pendingNextModel[primaryID] = nil
            let before = lastError
            lastError = nil
            await switchModel(model, for: primaryID)
            if lastError != nil { return .failed }
            lastError = before
            return .switched
        }

        // Working same-engine session or cross-engine switch with history: stage for the next sent message.
        pendingNextModel[primaryID] = model
        return .stagedForNextMessage(model)
    }

    /// A new session with `model` in the same project folder and permission mode as `sessionID`, selected. The old
    /// session stays as it is (a session in its own copy keeps the copy; the new one starts in the project folder).
    @discardableResult
    public func startSession(like sessionID: String, model: ModelRef) async -> SessionModel? {
        guard let session = byID[sessionID] else { return nil }
        do {
            let replacement = try await newSession(directory: projectFolder(for: session), model: model,
                                                   permissionMode: session.permissionMode)
            if let extra = extraFolders[sessionID] { extraFolders[replacement.id] = extra }
            return replacement
        } catch {
            if !askToTrust(after: error, model: model, retry: .startLike(sessionID: sessionID, model: model)) {
                lastError = "Could not start a session with \(modelName(model)): \(error.localizedDescription)"
            }
            return nil
        }
    }

    /// True for a top-level, idle session with nothing in it yet: no messages, no prompts, no queue, no subagents,
    /// and not an agent of a room.
    func canStartOver(_ session: SessionModel) async -> Bool {
        guard !session.isSubagent, !session.isWorking, session.pendingPermissions.isEmpty,
              queue(for: session.id).isEmpty, !deliveringSessionIDs.contains(session.id),
              (sessionAgentIDs[session.id] ?? []).isEmpty,
              children(of: session.id).isEmpty, !threadLinks.hasLinks(for: session.id) else { return false }
        if !session.transcriptLoaded { await loadSession(session.id) }
        return Self.holdsNoMessages(session)
    }

    /// True when the transcript has nothing but notices and errors (a slash command's note, a failed load).
    static func holdsNoMessages(_ session: SessionModel) -> Bool {
        !session.items.contains { item in
            switch item {
            case .notice, .error: false
            default: true
            }
        }
    }
}
