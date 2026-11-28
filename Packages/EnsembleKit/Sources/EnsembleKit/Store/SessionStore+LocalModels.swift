import Foundation

// Keeping the model list fresh, and knowing which local models can be used right now.
//
// The engine finds Ollama and LM Studio by itself and says so with events, so a runtime started after launch, or a
// model pulled later, shows up without a restart. The other way round the engine says nothing: it keeps listing a
// runtime's models after the runtime stops. `LocalModelsCenter` asks the runtimes themselves, and `localProblem` and
// `isUsable` read the answer, so such a model stays in the list with its reason instead of being offered as usable.

extension SessionStore {
    /// Engine events after which its model list may be different: a model or provider changed (a local runtime came
    /// or went, a key was added), or the config was edited.
    static let modelListEventTypes: Set<String> = ["model.updated", "provider.updated", "config.updated"]

    /// Reloads providers and models `modelReloadDelay` after the first of a burst of events, once for the burst.
    func scheduleModelReload() {
        guard modelReloadTask == nil else { return }
        let delay = modelReloadDelay
        modelReloadTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self else { return }
            // Cleared before the reload, so an event that arrives while it runs starts another.
            self.modelReloadTask = nil
            await self.refreshProviders()
        }
    }

    /// Hands the store the center that looks at the local runtimes, and the center the store's model list. From then
    /// on `localProblem` and `isUsable` know when a runtime does not answer.
    public func watchLocalModels(_ center: LocalModelsCenter?) {
        localModels = center
        guard let center else { return }
        center.engineModels = { [weak self] in self?.models ?? [] }
        center.reloadEngineModels = { [weak self] in await self?.refreshProviders() }
        center.onChange = { [weak self] in self?.localRuntimesDidChange() }
        localRuntimesDidChange()
        Task { [weak self] in await self?.followLocalRuntimeAddresses() }
    }

    /// Points the local runtime checks at the addresses the engine itself uses (an Ollama on another Mac set in
    /// OpenCode's config), so its models are not called "not running" because nothing answers on this Mac's default port.
    func followLocalRuntimeAddresses() async {
        guard let center = localModels, let source = engine as? any EngineLocalRuntimeAddresses,
              let addresses = await source.localRuntimeAddresses() else { return }
        let before = center.servers
        center.followEngineAddresses(addresses)
        if center.servers != before { await center.refresh(force: true) }
    }

    /// Why the model `ref` names cannot be used right now because of its local runtime: the runtime does not answer,
    /// it no longer has the model, or the model cannot call tools. Nil when it can be used, when the model is not on a
    /// local runtime, and when nothing looks at the runtimes.
    public func localProblem(for ref: ModelRef?) -> LocalModelProblem? {
        guard let ref, let center = localModels else { return nil }
        return center.problem(for: ref, engine: model(for: ref))
    }

    /// True when a session can use `model` now: its provider is signed in, the engine does not say it cannot call
    /// tools, and when it runs on a local runtime, that runtime answers and has it. Lists still show the others, with
    /// `localProblem(for:)` as the reason for a local one.
    public func isUsable(_ model: ModelInfo) -> Bool {
        model.available && model.supportsTools != false && localProblem(for: model.ref) == nil
    }

    /// Sets the default model to the first usable one, for when the user has chosen none. When no model is usable,
    /// the first one whose provider is signed in is taken, as before.
    func chooseFallbackDefaultModel() {
        let choice = models.first(where: isUsable)?.ref ?? models.first(where: \.available)?.ref
        isSettingFallbackDefault = true
        defaultModel = choice
        isSettingFallbackDefault = false
        defaultModelIsStoreChoice = choice != nil
    }

    /// A local runtime started, stopped or changed its models (`recheckStoreDefaultModel`).
    func localRuntimesDidChange() {
        recheckStoreDefaultModel()
    }

    /// A default model the store chose itself is chosen again when it cannot be used now (its local runtime stopped,
    /// its provider lost its account, the engine no longer lists it), so a pick made while nothing was usable moves to
    /// a usable model once one is listed. A default the user chose is never touched, even when it is the model the
    /// store had chosen. Runs when a local runtime changes and after the model list is reloaded.
    func recheckStoreDefaultModel() {
        guard defaultModelIsStoreChoice, let current = defaultModel else { return }
        if !(model(for: current).map(isUsable) ?? false) { chooseFallbackDefaultModel() }
    }
}
