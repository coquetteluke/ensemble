import Foundation

/// Scheduled runs through the store, so they follow the same rules as sessions you start yourself: the engine router
/// picks the engine for the model, untrusted folders get the same treatment (Claude without the folder's settings,
/// OpenCode on the private server, Gemini refuses), and the transcript, permission prompts and Hub work as usual.
extension SessionStore: ScheduleRunner {
    public func scheduleRefusal(for task: ScheduledTask) -> String? {
        var model = task.model ?? defaultModel(forFolder: task.directory)
        if let sessionID = task.continueSessionID {
            guard let session = byID[sessionID] else { return "The session it continues was deleted." }
            if isRunning(sessionID) || !(queues[sessionID] ?? []).isEmpty { return "The session it continues was busy." }
            // The model the prompt goes out on: a staged next-message model counts, as it does in `deliver`.
            model = effectiveModel(for: session) ?? model
        }
        return spendingCapRefusal(model: model)?.message
    }

    public func startScheduledRun(_ task: ScheduledTask, title: String) async throws -> ScheduleRunStart {
        if let sessionID = task.continueSessionID {
            guard let session = byID[sessionID] else { throw ScheduleRunError.sessionGone }
            let restore: PermissionMode? = session.permissionMode == task.permissionMode ? nil : session.permissionMode
            // Set on the engine even when the store already shows the task's mode: after a relaunch the store's mode
            // can be a guess, and the run must not inherit a looser mode the engine still holds.
            if restore == nil {
                // On the engine session that receives the prompt (a cross-engine backing one after a switch).
                let targetID = backingSessionID(for: session.id)
                do { try await engine.setPermissionMode(targetID, mode: task.permissionMode) } catch { throw ScheduleRunError.modeNotSet }
                threadLinks.updatePermissionMode(task.permissionMode, forBackingID: targetID, primaryID: session.id)
                permissionRulesChecked.insert(sessionID)
            } else {
                await setPermissionMode(task.permissionMode, for: sessionID)
                guard session.permissionMode == task.permissionMode else { throw ScheduleRunError.modeNotSet }
            }
            await send(task.prompt, to: sessionID)
            return ScheduleRunStart(sessionID: sessionID, restoreMode: restore)
        }
        let session = try await createScheduledSession(directory: task.directory, model: task.model,
                                                       permissionMode: task.permissionMode, title: title)
        await send(task.prompt, to: session.id)
        return ScheduleRunStart(sessionID: session.id)
    }

    public func scheduledRunState(sessionID: String) -> ScheduleRunState {
        guard let session = byID[sessionID] else { return .missing }
        if needsYouCount(sessionID) > 0 { return .needsYou }
        if isRunning(sessionID) { return .working }
        if session.activity == .failed {
            let message = session.items.reversed().lazy.compactMap { item -> String? in
                if case .error(_, let text) = item { text } else { nil }
            }.first
            return .failed(message)
        }
        return .idle
    }

    public func restoreScheduledMode(_ mode: PermissionMode, applied: PermissionMode, sessionID: String,
                                     checkApplied: Bool) async -> ScheduleModeRestoreResult {
        guard let session = byID[sessionID] else { return .sessionGone }
        if checkApplied, session.permissionMode != applied { return .leftAlone }
        // After a relaunch the store's mode may be a guess, so the engine is set even when it already shows `mode`.
        // Tightening is safe mid-turn (the next tool call asks); loosening waits until nothing runs.
        if isRunning(sessionID), mode.looseness >= applied.looseness { return .busy }
        // Plan is put back here rather than through `setPermissionMode`: that would record the task's mode as the one
        // before Plan (so Proceed would offer it) and show an error on every retry.
        if mode == .plan, session.permissionMode != .plan {
            let support = await loadPlanModeSupport(for: session.id)
            guard support.isSupported else { return .failed }
        }
        let previous = session.permissionMode
        session.permissionMode = mode
        permissionRulesChecked.insert(sessionID)
        // On the engine session that receives prompts (a cross-engine backing one after a switch).
        let targetID = backingSessionID(for: session.id)
        do {
            try await engine.setPermissionMode(targetID, mode: mode)
            threadLinks.updatePermissionMode(mode, forBackingID: targetID, primaryID: session.id)
            return .restored
        } catch {
            // No alert: the scheduler tries again later.
            if session.permissionMode == mode { session.permissionMode = previous }
            return .failed
        }
    }

    /// Creates a session for a scheduled run without selecting it (whatever you are looking at stays on screen).
    func createScheduledSession(directory: String, model: ModelRef?, permissionMode: PermissionMode,
                                title: String) async throws -> SessionModel {
        let info = try await engine.createSession(directory: directory, model: model ?? defaultModel(forFolder: directory), agent: nil,
                                                  permissionMode: permissionMode, parentID: nil)
        let session = upsertSession(info)
        session.permissionMode = permissionMode
        session.transcriptLoaded = true
        permissionRulesChecked.insert(session.id)
        await rename(session.id, to: title)
        return session
    }
}

public enum ScheduleRunError: Error, Equatable, LocalizedError {
    case sessionGone
    case modeNotSet

    public var errorDescription: String? {
        switch self {
        case .sessionGone: "The session it continues was deleted."
        case .modeNotSet: "The session's permission mode could not be set to the task's mode."
        }
    }
}
