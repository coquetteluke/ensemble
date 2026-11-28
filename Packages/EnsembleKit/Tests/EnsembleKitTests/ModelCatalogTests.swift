import Foundation
import Testing
@testable import EnsembleKit

/// The model picker's folders and payment options, from model lists shaped like the real engines' (the Claude CLI's
/// `initialize` models of 2.1.319, `agy acp` 1.5.10's config options, OpenCode 2.3's free models, and API models).
@Suite struct ModelCatalogTests {
    static func info(_ provider: String, _ id: String, _ name: String, providerName: String = "", context: Int? = nil,
                     available: Bool = true) -> ModelInfo {
        ModelInfo(ref: ModelRef(providerID: provider, id: id), name: name, providerName: providerName.isEmpty ? provider : providerName,
                  contextLimit: context, available: available)
    }

    /// The Claude CLI's list, in its order.
    static let claudeCLI: [ModelInfo] = [
        ("default", "Opus 5.5"), ("opus", "Opus 5.5"), ("claude-fable-5-2", "Fable 5.2"), ("sonnet", "Sonnet 5.5"),
        ("haiku", "Haiku 5.5"), ("fable", "Fable 5.1"), ("claude-haiku-4-5-20251001", "Haiku 4.5"), ("claude-sonnet-5", "Sonnet 5"),
        ("claude-opus-5", "Opus 5"), ("claude-fable-5", "Fable 5"), ("claude-opus-4-8", "Opus 4.8"), ("claude-opus-4-7", "Opus 4.7"),
        ("claude-opus-4-6", "Opus 4.6"), ("claude-sonnet-4-6", "Sonnet 4.6"),
    ].map { info("claude-code", $0.0, $0.1, providerName: "Claude (your subscription)", context: 1_000_000) }

    /// `agy acp`'s model option.
    static let antigravity: [ModelInfo] = [
        ("gemini-4-carbon", "Gemini 4 Carbon"), ("gemini-4-argon", "Gemini 4 Argon"), ("gemini-4-hydrogen", "Gemini 4 Hydrogen"),
        ("gemini-pro-orchestrator", "Orchestrator (Carbon)"), ("gemini-pro-orchestrator-argon", "Orchestrator (Argon)"),
        ("gemini-3.8-flash", "Gemini 3.8 Flash"), ("claude-sonnet-4-6", "Claude Sonnet 4.6 (Thinking)"),
        ("claude-opus-4-6-thinking", "Claude Opus 4.6 (Thinking)"), ("gpt-oss-120b-medium", "GPT-OSS 120B (Medium)"),
    ].map { info("antigravity", $0.0, $0.1, providerName: "Gemini (your Google AI subscription)") }

    static let openCodeFree: [ModelInfo] = [
        ("big-pickle", "Big Pickle"), ("deepseek-v4.1-flash-free", "DeepSeek V4.1 Flash Free"), ("hy4-flash-free", "Hy4 flash Free"),
        ("nemotron-3.5-super-vl-free", "Nemotron 3.5 Super VL Free"), ("nemotron-3.5-lightning-free", "Nemotron 3.5 Lightning Free"),
    ].map { info("opencode", $0.0, $0.1, providerName: "OpenCode Zen") }

    static let apiModels: [ModelInfo] = [
        info("openai", "gpt-5.5", "GPT-5.5", providerName: "OpenAI"),
        info("openai", "gpt-5.5-mini", "GPT-5.5 mini", providerName: "OpenAI"),
        info("openai", "gpt-4.1", "GPT-4.1", providerName: "OpenAI"),
        info("openai", "o3", "o3", providerName: "OpenAI"),
        info("xai", "grok-5", "Grok 5", providerName: "xAI"),
        info("xai", "grok-code-fast-1", "Grok Code Fast 1", providerName: "xAI"),
        info("google", "gemini-2.5-pro", "Gemini 2.5 Pro", providerName: "Google"),
        info("anthropic", "claude-opus-5-5", "Claude Opus 5.5", providerName: "Anthropic"),
        info("deepseek", "deepseek-v4.1-flash", "DeepSeek V4.1 Flash", providerName: "DeepSeek"),
        info("ollama", "llama3.3:70b", "Llama 3.3 70B", providerName: "Ollama"),
    ]

    static let billing: [String: ModelBilling] = [
        "claude-code": .subscription, "claude-code-api": .apiKey, "antigravity": .subscription,
        "opencode": .free, "openai": .subscription, "ollama": .local,
    ]

    static var everything: [ModelInfo] { claudeCLI + antigravity + openCodeFree + apiModels }

    private func folder(_ id: String, _ folders: [ModelFolder]) -> ModelFolder? { folders.first { $0.id == id } }

    // MARK: Reading ids

    @Test func readsMakerTierAndVersionFromIDs() {
        func identity(_ provider: String, _ id: String, _ name: String = "") -> ModelIdentity {
            ModelCatalog.identity(of: Self.info(provider, id, name.isEmpty ? id : name))
        }
        let sonnet = identity("anthropic", "claude-3-5-sonnet-20241022")
        #expect(sonnet.maker == .claude && sonnet.tier == "sonnet" && sonnet.version == [3, 5])
        let haiku = identity("claude-code", "claude-haiku-4-5-20251001", "Haiku 4.5")
        #expect(haiku.tier == "haiku" && haiku.version == [4, 5])
        let alias = identity("claude-code", "opus", "Opus 5.5")
        #expect(alias.maker == .claude && alias.tier == "opus" && alias.version == [5, 5] && alias.name == "Opus 5.5")
        let defaultModel = identity("claude-code", "default", "Opus 5.5")
        #expect(defaultModel.tier == "opus" && defaultModel.version == [5, 5])
        let routed = identity("openrouter", "anthropic/claude-opus-5.5", "Anthropic: Claude Opus 5.5")
        #expect(routed.maker == .claude && routed.tier == "opus" && routed.version == [5, 5])
        let gpt = identity("openai", "gpt-4o-2024-08-06")
        #expect(gpt.maker == .chatGPT && gpt.version == [4])
        let qwen = identity("openrouter", "qwen/qwen3-coder-480b-a35b-instruct")
        #expect(qwen.maker == .qwen && qwen.version == [3] && qwen.tier == "coder-480b-a35b-instruct")
        let kimi = identity("moonshotai", "kimi-k2.5")
        #expect(kimi.maker == .kimi && kimi.version == [2, 5])
        let grok = identity("xai", "grok-code-fast-1")
        #expect(grok.maker == .grok && grok.tier == "code-fast" && grok.version == [1])
        let deepseek = identity("opencode", "deepseek-v4.1-flash-free", "DeepSeek V4.1 Flash Free")
        #expect(deepseek.maker == .deepSeek && deepseek.tier == "flash" && deepseek.version == [4, 1])
        #expect(deepseek.name == "DeepSeek V4.1 Flash" && deepseek.tagged)
        let lite = identity("google", "gemini-2.5-flash-lite")
        #expect(lite.maker == .gemini && lite.tier == "flash-lite" && lite.version == [2, 5])
        let effort = identity("antigravity", "gemini-4-carbon-medium", "Gemini 4 Carbon (Medium)")
        #expect(effort.tier == "carbon" && effort.version == [4] && effort.name == "Gemini 4 Carbon")
        // An effort word that is part of the model's name stays.
        let codexMax = identity("openai", "gpt-5.1-codex-max", "GPT-5.1 Codex Max")
        #expect(codexMax.tier == "codex-max")
        let thinking = identity("antigravity", "claude-opus-4-6-thinking", "Claude Opus 4.6 (Thinking)")
        // Another maker's model run by Antigravity is its own row in the Gemini folder, never the Claude engine's model.
        #expect(thinking.maker == .gemini && thinking.tier == "antigravity-claude-opus-4.6" && thinking.version.isEmpty)
        #expect(thinking.name == "Claude Opus 4.6")
        let unknown = identity("opencode", "big-pickle", "Big Pickle")
        #expect(unknown.maker == nil && unknown.tier == "big-pickle")
        let oss = identity("antigravity", "gpt-oss-120b-medium", "GPT-OSS 120B (Medium)")
        #expect(oss.maker == .gemini && oss.tier == "antigravity-chatgpt-oss-120b" && oss.version.isEmpty)
        let apiOSS = identity("openrouter", "gpt-oss-120b", "GPT-OSS 120B")
        #expect(apiOSS.maker == .chatGPT && apiOSS.tier == "oss-120b")
    }

    // MARK: Folders

    @Test func foldersFollowTheMakersInOrder() {
        let folders = ModelCatalog.folders(Self.everything, billing: Self.billing)
        #expect(folders.map(\.id) == ["claude", "gemini", "chatgpt", "grok", "deepseek", "free", "local"])
        #expect(folders.map(\.maker.name) == ["Claude", "Gemini", "ChatGPT", "Grok", "DeepSeek", "Free", "On this Mac"])
    }

    @Test func claudeShowsTheNewestOfEachTierOnceThenOlderModels() throws {
        let folders = ModelCatalog.folders(Self.everything, billing: Self.billing)
        let claude = try #require(folder("claude", folders))
        #expect(claude.current.map(\.name) == ["Fable 5.2", "Opus 5.5", "Sonnet 5.5", "Haiku 5.5"])
        #expect(claude.older.map(\.name) == ["Fable 5.1", "Fable 5", "Opus 5", "Opus 4.8", "Opus 4.7", "Opus 4.6", "Sonnet 5",
                                             "Sonnet 4.6", "Haiku 4.5"])
        // `default` folds into Opus 5.5; the alias is the route used.
        let opus = claude.current[1]
        #expect(opus.contains(ModelRef(providerID: "claude-code", id: "default")))
        #expect(opus.contains(ModelRef(providerID: "claude-code", id: "opus", variant: "high")))
        #expect(opus.contains(ModelRef(providerID: "claude-code", id: "opus[1m]")))
        #expect(opus.routes.map(\.ref.description) == ["claude-code/opus", "anthropic/claude-opus-5-5"])
        #expect(opus.routes.map(\.billing) == [.subscription, .apiKey])
        #expect(opus.contextLimit == 1_000_000)
        #expect(opus.id == "claude|opus|5.5")
        // The same Claude model through Google's plan is not mixed in: it is a row of the Gemini folder.
        let sonnet46 = try #require(claude.older.first { $0.name == "Sonnet 4.6" })
        #expect(sonnet46.routes.map(\.ref.providerID) == ["claude-code"])
        #expect(!claude.all.contains { $0.routes.contains { $0.ref.providerID == "antigravity" } })
        #expect(!folders.contains { $0.id == "other" })
    }

    @Test func geminiAndOtherMakersKeepEngineOrderForTheirOwnTiers() throws {
        let folders = ModelCatalog.folders(Self.everything, billing: Self.billing)
        let gemini = try #require(folder("gemini", folders))
        #expect(gemini.current.map(\.name) == ["Gemini 4 Carbon", "Gemini 4 Argon", "Gemini 4 Hydrogen", "Orchestrator (Carbon)",
                                               "Orchestrator (Argon)", "Gemini 3.8 Flash", "Claude Sonnet 4.6", "Claude Opus 4.6",
                                               "GPT-OSS 120B"])
        // Two major versions behind the newest Gemini: older, although it is the newest Pro on the API.
        #expect(gemini.older.map(\.name) == ["Gemini 2.5 Pro"])

        let chatGPT = try #require(folder("chatgpt", folders))
        #expect(chatGPT.current.map(\.name) == ["GPT-5.5", "GPT-5.5 mini"])
        #expect(Set(chatGPT.older.map(\.name)) == ["GPT-4.1", "o3"])

        let grok = try #require(folder("grok", folders))
        #expect(grok.current.map(\.name) == ["Grok 5", "Grok Code Fast 1"])

        // The free DeepSeek model is the same model as the API one: one entry, free first.
        let deepSeek = try #require(folder("deepseek", folders))
        #expect(deepSeek.all.map(\.name) == ["DeepSeek V4.1 Flash"])
        #expect(deepSeek.all[0].routes.map(\.billing) == [.free, .apiKey])

        let free = try #require(folder("free", folders))
        #expect(free.current.map(\.name) == ["Big Pickle", "Hy4 flash", "Nemotron 3.5 Super VL", "Nemotron 3.5 Lightning"])
        #expect(free.older.isEmpty)

        let local = try #require(folder("local", folders))
        #expect(local.all.map(\.name) == ["Llama 3.3 70B"])
    }

    @Test func effortVariantsOfOneModelAreOneEntry() throws {
        let models = [("gemini-4-carbon-medium", "Gemini 4 Carbon (Medium)"), ("gemini-4-carbon-high", "Gemini 4 Carbon (High)"),
                      ("gemini-4-carbon-low", "Gemini 4 Carbon (Low)"), ("gemini-3.8-flash-high", "Gemini 3.8 Flash (High)")]
            .map { Self.info("antigravity", $0.0, $0.1) }
        let gemini = try #require(ModelCatalog.folders(models, billing: nil).first)
        #expect(gemini.current.map(\.name) == ["Gemini 4 Carbon", "Gemini 3.8 Flash"])
        #expect(gemini.current[0].routes.count == 1)
        #expect(gemini.current[0].refs.count == 3)
        #expect(gemini.current[0].contains(ModelRef(providerID: "antigravity", id: "gemini-4-carbon-low")))
    }

    @Test func lookupsAndSearch() throws {
        let folders = ModelCatalog.folders(Self.everything, billing: Self.billing)
        #expect(ModelCatalog.folder(for: ModelRef(providerID: "claude-code", id: "sonnet"), in: folders)?.id == "claude")
        #expect(ModelCatalog.choice(for: ModelRef(providerID: "antigravity", id: "gemini-3.8-flash"), in: folders)?.name == "Gemini 3.8 Flash")
        #expect(ModelCatalog.choice(for: ModelRef(providerID: "nowhere", id: "x"), in: folders) == nil)
        #expect(ModelCatalog.search("sonnet 4.6", in: folders).map(\.name) == ["Sonnet 4.6", "Claude Sonnet 4.6"])
        #expect(ModelCatalog.search("GOOGLE AI", in: folders).count == 9)
        #expect(ModelCatalog.search("fable", in: folders).map(\.name) == ["Fable 5.2", "Fable 5.1", "Fable 5"])
        #expect(ModelCatalog.search("  ", in: folders).isEmpty)
    }

    @Test func freeAndLocalModelsStayInTheirFolders() throws {
        let folders = ModelCatalog.folders(Self.everything, billing: Self.billing)
        // A maker's model opens its own folder at the top.
        #expect(ModelCatalog.topFolder(for: ModelRef(providerID: "claude-code", id: "sonnet"), in: folders)?.id == "claude")
        // A free or local model keeps its folder closed; the first maker's folder is on top instead.
        #expect(ModelCatalog.folder(for: ModelRef(providerID: "opencode", id: "big-pickle"), in: folders)?.id == "free")
        #expect(ModelCatalog.topFolder(for: ModelRef(providerID: "opencode", id: "big-pickle"), in: folders)?.id == "claude")
        #expect(ModelCatalog.topFolder(for: ModelRef(providerID: "ollama", id: "llama3.3:70b"), in: folders)?.id == "claude")
        #expect(ModelCatalog.topFolder(for: nil, in: folders)?.id == "claude")
        // With only free models there is nothing else to show, so the Free folder is on top.
        let onlyFree = ModelCatalog.folders(Array(Self.openCodeFree.prefix(1)), billing: Self.billing)
        #expect(onlyFree.map(\.id) == ["free"])
        #expect(ModelCatalog.topFolder(for: nil, in: onlyFree)?.id == "free")
    }

    // MARK: On this Mac

    /// Three Ollama tags of one model, as OpenCode 2.3.0 lists them (`Fixtures/models-local.json`).
    @Test func everyOllamaTagIsItsOwnRow() throws {
        let wire = try Fixtures.decode(Wire.LocationEnvelope<[Wire.Model]>.self, "models-local.json").data
        let tags = wire.map { ModelInfo(wire: $0, providerName: "Ollama") }
        let folders = ModelCatalog.folders(Self.everything + tags, billing: Self.billing)
        let local = try #require(folder("local", folders))
        #expect(local.current.map(\.name) == ["Llama 3.3 70B", "qwen2.5-coder:3b-base", "qwen2.5-coder:7b", "qwen2.5-coder:7b-base"])
        #expect(local.older.isEmpty)
        #expect(local.current.map(\.id) == ["local|ollama/llama3.3:70b|", "local|ollama/qwen2.5-coder:3b-base|",
                                            "local|ollama/qwen2.5-coder:7b|", "local|ollama/qwen2.5-coder:7b-base|"])
        #expect(Set(local.current.map(\.id)).count == 4)
        // Each row runs its own model, and says whether that model can call tools.
        let rows = Array(local.current.dropFirst())
        #expect(rows.map { $0.routes.map(\.ref.description) } == [["ollama/qwen2.5-coder:3b-base"], ["ollama/qwen2.5-coder:7b"],
                                                                   ["ollama/qwen2.5-coder:7b-base"]])
        #expect(rows.map { $0.primary?.supportsTools } == [false, true, false])
        #expect(rows.allSatisfy { $0.primary?.inputKinds == ["text"] && $0.primary?.billing == .local && $0.contextLimit == 32768 })
        for tag in tags {
            let choice = try #require(ModelCatalog.choice(for: tag.ref, in: folders))
            #expect(choice.refs == [tag.ref])
            #expect(ModelCatalog.resolvedRef(for: tag.ref, in: folders) == tag.ref)
            #expect(ModelCatalog.folder(for: tag.ref, in: folders)?.id == "local")
        }
        #expect(ModelCatalog.search("7b-base", in: folders).map(\.name) == ["qwen2.5-coder:7b-base"])
        #expect(ModelCatalog.search("ollama qwen", in: folders).count == 3)
    }

    @Test func theSameModelInLMStudioAndOllamaIsTwoRows() throws {
        let models = [
            Self.info("lmstudio", "gemma-4-12b-it", "Gemma 4 12B Instruct", providerName: "LM Studio", context: 16384),
            Self.info("ollama", "gemma-4-12b-it", "Gemma 4 12B Instruct", providerName: "Ollama", context: 8192),
            // The same model billed to a key is a cloud model: it stays in its maker's folder.
            Self.info("google", "gemma-4-12b-it", "Gemma 4 12B Instruct", providerName: "Google"),
        ]
        let folders = ModelCatalog.folders(models, billing: ["lmstudio": .local, "ollama": .local, "google": .apiKey])
        #expect(folders.map(\.id) == ["gemini", "local"])
        let local = try #require(folder("local", folders))
        #expect(local.current.map(\.name) == ["Gemma 4 12B Instruct", "Gemma 4 12B Instruct"])
        #expect(local.older.isEmpty)
        #expect(local.current.map(\.id) == ["local|lmstudio/gemma-4-12b-it|", "local|ollama/gemma-4-12b-it|"])
        #expect(local.current.map { $0.routes.map(\.providerName) } == [["LM Studio"], ["Ollama"]])
        #expect(local.current.map(\.contextLimit) == [16384, 8192])
        let inOllama = ModelRef(providerID: "ollama", id: "gemma-4-12b-it")
        #expect(ModelCatalog.choice(for: inOllama, in: folders)?.id == "local|ollama/gemma-4-12b-it|")
        #expect(ModelCatalog.resolvedRef(for: inOllama, in: folders) == inOllama)
        #expect(folder("gemini", folders)?.all.map { $0.routes.map(\.ref.providerID) } == [["google"]])
    }

    @Test func aModelOnThisMacKeepsItsNameAsTheRuntimeGivesIt() throws {
        // Words that are tags on a cloud model ("Free", "(Thinking)", a leading "Claude") stay on a local one.
        let models = [Self.info("ollama", "claude-free:latest", "Claude Free (Thinking)"), Self.info("ollama", "default", "default")]
        let local = try #require(ModelCatalog.folders(models, billing: ["ollama": .local]).first)
        #expect(local.maker == .local)
        #expect(local.current.map(\.name) == ["Claude Free (Thinking)", "default"])
        #expect(local.current.map(\.tier) == ["ollama/claude-free:latest", "ollama/default"])
        #expect(local.current.allSatisfy { $0.version.isEmpty })
    }

    @Test func cloudModelsWithATagAfterAColonStillMerge() throws {
        // On a cloud provider the part after the colon is a tag of the same model: one row, two ways to run it.
        let models = [
            Self.info("openrouter", "deepseek/deepseek-v4.1-flash:free", "DeepSeek V4.1 Flash (free)", providerName: "OpenRouter"),
            Self.info("deepseek", "deepseek-v4.1-flash", "DeepSeek V4.1 Flash", providerName: "DeepSeek"),
            Self.info("openrouter", "deepseek/deepseek-v4.1-flash", "DeepSeek V4.1 Flash", providerName: "OpenRouter"),
        ]
        let folders = ModelCatalog.folders(models, billing: ["openrouter": .apiKey, "deepseek": .apiKey])
        #expect(folders.map(\.id) == ["deepseek"])
        let choice = try #require(folders.first?.all.first)
        #expect(folders.first?.all.count == 1)
        #expect(choice.id == "deepseek|flash|4.1")
        #expect(choice.name == "DeepSeek V4.1 Flash")
        // Within one provider the id without a tag is the route.
        #expect(choice.routes.map(\.ref.description) == ["openrouter/deepseek/deepseek-v4.1-flash", "deepseek/deepseek-v4.1-flash"])
        #expect(choice.refs.count == 3)
    }

    @Test func withoutBillingClaudeAndGoogleAreSubscriptions() throws {
        let folders = ModelCatalog.folders(Self.claudeCLI + [Self.info("claude-code-api", "opus", "Opus 5.5")], billing: nil)
        let opus = try #require(folders.first?.current.first { $0.tier == "opus" })
        #expect(opus.routes.map(\.billing) == [.subscription, .apiKey])
        #expect(opus.primary?.ref.providerID == "claude-code")
    }

    // MARK: Paying

    @Test func claudeOffersTheSubscriptionAndAnAPIKeyToEnter() throws {
        let folders = ModelCatalog.folders(Self.claudeCLI, billing: Self.billing)
        let opus = try #require(folders.first?.current.first { $0.tier == "opus" })
        let providers = [ProviderInfo(id: "claude-code", name: "Claude (your subscription)", connected: true),
                         ProviderInfo(id: "claude-code-api", name: "Claude (API key)", connected: false)]
        let options = ModelAccess.options(for: opus, providers: providers)
        #expect(options.map(\.title) == ["Claude subscription", "Anthropic API key"])
        #expect(options[0].isReady && options[0].ref == ModelRef(providerID: "claude-code", id: "opus"))
        #expect(options[1].missingKey == ModelKeyTarget(providerID: "claude-code-api", title: "Anthropic API key", storage: .keychain))
        #expect(options[1].ref == ModelRef(providerID: "claude-code-api", id: "opus"))
        #expect(ModelAccess.automatic(options, remembered: nil) == nil)
        #expect(ModelAccess.automatic(options, remembered: "claude-code")?.id == "claude-code")
        // A remembered option that still needs its key is not used without asking.
        #expect(ModelAccess.automatic(options, remembered: "claude-code-api") == nil)

        // With the key saved, the engine lists the API models too: both options are ready.
        let withKey = ModelCatalog.folders(Self.claudeCLI + [Self.info("claude-code-api", "opus", "Opus 5.5")], billing: Self.billing)
        let opusWithKey = try #require(withKey.first?.current.first { $0.tier == "opus" })
        let ready = ModelAccess.options(for: opusWithKey, providers: providers)
        #expect(ready.map(\.id) == ["claude-code", "claude-code-api"])
        #expect(ready.allSatisfy { $0.isReady })
        #expect(ModelAccess.current(ready, ref: ModelRef(providerID: "claude-code-api", id: "opus", variant: "max"))?.id == "claude-code-api")
    }

    @Test func chatGPTSignInAndOpenAIKeyAreTwoOptionsOfOneProvider() throws {
        let gpt = try #require(ModelCatalog.folders([Self.info("openai", "gpt-5.5", "GPT-5.5", providerName: "OpenAI")],
                                                    billing: ["openai": .subscription]).first?.current.first)
        let providers = [ProviderInfo(id: "openai", name: "OpenAI", connected: true)]
        let signedIn = ["openai": ModelProviderAccess(hasSignIn: true, hasKey: false, acceptsKey: true)]
        let options = ModelAccess.options(for: gpt, providers: providers, access: signedIn)
        #expect(options.map(\.title) == ["ChatGPT sign-in", "OpenAI API key"])
        #expect(options[0].credential == nil && options[0].isReady)
        #expect(options[1].missingKey?.providerID == "openai" && options[1].credential == .key)

        let both = ["openai": ModelProviderAccess(hasSignIn: true, hasKey: true, acceptsKey: true, activeMethod: .key)]
        let ready = ModelAccess.options(for: gpt, providers: providers, access: both)
        #expect(ready.map(\.credential) == [.oauth, .key])
        #expect(ready.allSatisfy { $0.isReady })
        #expect(ModelAccess.current(ready, ref: gpt.routes[0].ref, access: both)?.id == "openai#key")
    }

    @Test func geminiOnTheGooglePlanOffersAGeminiKeyToAdd() throws {
        let folders = ModelCatalog.folders(Self.antigravity, billing: Self.billing)
        let carbon = try #require(folder("gemini", folders)?.current.first)
        let providers = [ProviderInfo(id: "antigravity", name: "Gemini (your Google AI subscription)", connected: true),
                         ProviderInfo(id: "google", name: "Google", connected: false)]
        let options = ModelAccess.options(for: carbon, providers: providers)
        #expect(options.map(\.title) == ["Google AI subscription", "Gemini API key"])
        #expect(options[1].ref == nil && options[1].missingKey?.storage == .openCode)
        // Once a Google key is saved, a model the API does not list gets no key option.
        let connected = [providers[0], ProviderInfo(id: "google", name: "Google", connected: true)]
        #expect(ModelAccess.options(for: carbon, providers: connected).map(\.id) == ["antigravity"])
        // Without the provider at all, nothing is offered beyond the subscription.
        #expect(ModelAccess.options(for: carbon, providers: [providers[0]]).count == 1)
        #expect(ModelAccess.automatic(ModelAccess.options(for: carbon, providers: [providers[0]]), remembered: nil)?.id == "antigravity")
    }

    @Test func theSwitchShowsShortTitlesUnlessTwoReadTheSame() throws {
        let folders = ModelCatalog.folders(Self.claudeCLI, billing: Self.billing)
        let opus = try #require(folders.first?.current.first { $0.tier == "opus" })
        let providers = [ProviderInfo(id: "claude-code", name: "Claude (your subscription)", connected: true),
                         ProviderInfo(id: "claude-code-api", name: "Claude (API key)", connected: false)]
        // Before any key is saved, the switch already offers the API key (to be entered).
        let options = ModelAccess.options(for: opus, providers: providers)
        #expect(ModelAccess.switchTitles(options) == ["Subscription", "API key"])
        #expect(options[1].missingKey != nil)

        let gpt = try #require(ModelCatalog.folders([Self.info("openai", "gpt-5.5", "GPT-5.5", providerName: "OpenAI")],
                                                    billing: ["openai": .subscription]).first?.current.first)
        let both = ["openai": ModelProviderAccess(hasSignIn: true, hasKey: true, acceptsKey: true)]
        let signIn = ModelAccess.options(for: gpt, providers: [ProviderInfo(id: "openai", name: "OpenAI", connected: true)], access: both)
        #expect(ModelAccess.switchTitles(signIn) == ["Sign-in", "API key"])

        // Two key options (the CLI's and OpenCode's Anthropic key) keep their whole titles; the rest stay short.
        let twoKeys = [
            ModelAccessOption(id: "claude-code", billing: .subscription, title: "Claude subscription", ref: nil),
            ModelAccessOption(id: "anthropic", billing: .apiKey, title: "Anthropic API key", ref: nil),
            ModelAccessOption(id: "claude-code-api", billing: .apiKey, title: "Anthropic API key (Claude agent)", ref: nil),
        ]
        #expect(ModelAccess.switchTitles(twoKeys) == ["Subscription", "Anthropic API key", "Anthropic API key (Claude agent)"])
    }

    @Test func theChipSaysHowTheSessionsModelIsPaidFor() {
        let claude = [ProviderInfo(id: "claude-code", name: "Claude (your subscription)", connected: true),
                      ProviderInfo(id: "claude-code-api", name: "Claude (API key)", connected: false)]
        let onPlan = ModelAccess.way(for: ModelRef(providerID: "claude-code", id: "opus"), providers: claude)
        #expect(onPlan?.shortTitle == "Subscription" && onPlan?.title == "Claude subscription")
        let onKey = ModelAccess.way(for: ModelRef(providerID: "claude-code-api", id: "opus", variant: "max"), providers: claude)
        #expect(onKey?.shortTitle == "API key" && onKey?.title == "Anthropic API key")
        // Without the Claude engine's key route the subscription is the only way: the chip says nothing extra.
        #expect(ModelAccess.way(for: ModelRef(providerID: "claude-code", id: "opus"), providers: [claude[0]]) == nil)
        #expect(ModelAccess.way(for: nil, providers: claude) == nil)

        // OpenAI signed in both ways follows the active credential; signed in one way it has one way.
        let openAI = [ProviderInfo(id: "openai", name: "OpenAI", connected: true)]
        let gpt = ModelRef(providerID: "openai", id: "gpt-5.5")
        let keyActive = ["openai": ModelProviderAccess(hasSignIn: true, hasKey: true, acceptsKey: true, activeMethod: .key)]
        #expect(ModelAccess.way(for: gpt, providers: openAI, access: keyActive)?.title == "OpenAI API key")
        let signInOnly = ["openai": ModelProviderAccess(hasSignIn: true, hasKey: false, acceptsKey: true)]
        #expect(ModelAccess.way(for: gpt, providers: openAI, access: signInOnly)?.shortTitle == "Sign-in")
        let keyOnly = ["openai": ModelProviderAccess(hasSignIn: false, hasKey: true, acceptsKey: true)]
        #expect(ModelAccess.way(for: gpt, providers: openAI, access: keyOnly) == nil)
    }

    @Test func providerAccessComesFromConnectionsWithoutSecrets() {
        let integration = OpenCodeIntegration(
            id: "openai", name: "OpenAI",
            methods: [.init(kind: .key), .init(kind: .oauth, methodID: "chatgpt", label: "Sign in with ChatGPT")],
            connections: [.init(kind: .credential, credentialID: "crd_oauth", method: .oauth),
                          .init(kind: .credential, credentialID: "crd_key", method: .key)])
        let access = ModelProviderAccess(integration: integration, activeCredentialIDs: ["crd_oauth"])
        #expect(access == ModelProviderAccess(hasSignIn: true, hasKey: true, acceptsKey: true, activeMethod: .oauth))
    }

    @Test func singlePickersDeduplicateOpusAndResolveAliases() throws {
        let folders = ModelCatalog.folders(Self.everything, billing: Self.billing)
        let allChoices = folders.flatMap(\.all)
        let opusChoices = allChoices.filter { $0.tier == "opus" && $0.version == [5, 5] }
        #expect(opusChoices.count == 1)
        let opus = try #require(opusChoices.first)
        // `claude-code/default` resolves to the canonical `claude-code/opus` subscription route.
        #expect(ModelCatalog.resolvedRef(for: ModelRef(providerID: "claude-code", id: "default"), in: folders)
                == ModelRef(providerID: "claude-code", id: "opus"))
        // Choosing an alternate available provider keeps that route selected.
        #expect(ModelCatalog.resolvedRef(for: ModelRef(providerID: "anthropic", id: "claude-opus-5-5"), in: folders)
                == ModelRef(providerID: "anthropic", id: "claude-opus-5-5"))
        #expect(ModelCatalog.pickerRoute(for: opus, selected: nil)?.ref == ModelRef(providerID: "claude-code", id: "opus"))
        // An unavailable selected route falls back to the ready primary route.
        let withUnavailableAPI = ModelCatalog.folders(
            Self.claudeCLI + [Self.info("anthropic", "claude-opus-5-5", "Claude Opus 5.5", available: false)],
            billing: Self.billing
        )
        let resolvedFallback = ModelCatalog.resolvedRef(
            for: ModelRef(providerID: "anthropic", id: "claude-opus-5-5"),
            in: withUnavailableAPI
        )
        #expect(resolvedFallback == ModelRef(providerID: "claude-code", id: "opus"))
    }
}
