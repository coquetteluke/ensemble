import Foundation
import EnsembleKit

/// Ollama and LM Studio as sample data, for `--preview` and the snapshots. A center made from these never asks this
/// Mac's runtimes and never starts anything (`LocalModelsCenter.fixed`).
enum LocalModelSamples {
    /// Ollama running with three models: one that fits an agent, one without tool calling, one with a small context.
    /// LM Studio installed and not running.
    static var statuses: [LocalServerStatus] { [ollamaRunning, lmStudioStopped] }

    /// Neither runtime is installed.
    static var nothingInstalled: [LocalServerStatus] {
        [LocalServerStatus(server: LocalServer(.ollama), state: .notInstalled),
         LocalServerStatus(server: LocalServer(.lmStudio), state: .notInstalled)]
    }

    /// Ollama 0.40.17 as it runs on a Mac whose Context length setting is 8k: the coder model sets its own 32k.
    static var ollamaRunning: LocalServerStatus {
        LocalServerStatus(server: LocalServer(.ollama), state: .running(version: "0.40.17"), models: [coder, coderBase, llama],
                          defaultContext: 8192)
    }

    static var lmStudioStopped: LocalServerStatus {
        LocalServerStatus(server: LocalServer(.lmStudio), state: .notRunning)
    }

    /// LM Studio running with nothing but the embedding model it comes with, as captured from LM Studio on 2026-11-27.
    static var lmStudioEmbeddingOnly: LocalServerStatus {
        LocalServerStatus(server: LocalServer(.lmStudio), state: .running(version: nil), models: [nomicEmbed])
    }

    static let nomicEmbed = LocalModel(serverID: "lmstudio", modelID: "text-embedding-nomic-embed-text-v1.5", name: "Nomic Embed Text v1.5",
                                       quantization: "Q4_K_M", format: "gguf", sizeBytes: 84_106_624, trainedContext: 2048,
                                       isChatModel: false)

    static let coder = LocalModel(serverID: "ollama", modelID: "qwen2.5-coder:7b", family: "qwen2", parameterSize: "7.6B",
                                  quantization: "Q4_K_M", format: "gguf", sizeBytes: 4_683_087_561, trainedContext: 32768,
                                  runningContext: 32768, loaded: true, tools: .yes, vision: .no)
    static let coderBase = LocalModel(serverID: "ollama", modelID: "qwen2.5-coder:3b-base", family: "qwen2", parameterSize: "3.1B",
                                      quantization: "Q4_K_M", format: "gguf", sizeBytes: 1_929_910_826, trainedContext: 32768,
                                      runningContext: 8192, tools: .no, vision: .no)
    static let llama = LocalModel(serverID: "ollama", modelID: "llama3.1:8b", family: "llama", parameterSize: "8.0B",
                                  quantization: "Q4_K_M", format: "gguf", sizeBytes: 4_920_753_328, trainedContext: 131_072,
                                  runningContext: 8192, tools: .yes, vision: .no)
    /// A model that reads pictures and nearly fills a 16 GB Mac.
    static let mistral = LocalModel(serverID: "ollama", modelID: "mistral-small3.1:24b", family: "mistral3", parameterSize: "24.0B",
                                    quantization: "Q4_K_M", format: "gguf", sizeBytes: 15_486_473_446, trainedContext: 131_072,
                                    runningContext: 32768, tools: .yes, vision: .yes)

    /// The engine's list for these runtimes, as OpenCode lists them: LM Studio's model stays listed after it stops.
    static let engineModels: [ModelInfo] = [
        ModelInfo(ref: coder.ref, name: coder.modelID, providerName: "Ollama", contextLimit: 32768, supportsTools: true,
                  inputKinds: ["text"]),
        ModelInfo(ref: coderBase.ref, name: coderBase.modelID, providerName: "Ollama", contextLimit: 32768, supportsTools: false,
                  inputKinds: ["text"]),
        ModelInfo(ref: llama.ref, name: llama.modelID, providerName: "Ollama", contextLimit: 131_072, supportsTools: true,
                  inputKinds: ["text"]),
        ModelInfo(ref: ModelRef(providerID: "lmstudio", id: "gemma-4-12b-it"), name: "Gemma 4 12B Instruct", providerName: "LM Studio",
                  contextLimit: 16384, supportsTools: true, inputKinds: ["text", "image"]),
    ]

    /// The engine's entry for `mistral`.
    static let mistralInfo = ModelInfo(ref: mistral.ref, name: mistral.modelID, providerName: "Ollama", contextLimit: 131_072,
                                       supportsTools: true, inputKinds: ["text", "image"])

    /// A center that shows `statuses` and touches nothing.
    @MainActor
    static func center(_ statuses: [LocalServerStatus] = statuses) -> LocalModelsCenter {
        .fixed(statuses)
    }

    // MARK: Beyond Ollama and LM Studio

    /// llama.cpp's server found on its usual port, serving one model it does not say can call tools. OpenCode does
    /// not know it yet.
    static var llamaCppFound: LocalServerStatus {
        LocalServerStatus(server: .detected(.llamaCpp), state: .running(version: "b6100"), models: [llamaFile])
    }

    static let llamaFile = LocalModel(serverID: "ensemble-llamacpp", modelID: "../models/Qwen2.5-Coder-14B-Instruct-Q4_K_M.gguf",
                                      name: "Qwen2.5-Coder-14B-Instruct-Q4_K_M", parameterSize: "14.8B", format: "gguf",
                                      sizeBytes: 8_988_110_976, trainedContext: 32768, runningContext: 16384, loaded: true)

    /// A server the user added by its address: MLX on another Mac, two models. One was tested and calls tools, one
    /// was not tested, and one is new since its entry in OpenCode's config was written.
    static var macMini: LocalServerStatus {
        let server = LocalServer(.custom, root: URL(string: "http://192.168.1.30:8080")!, id: "ensemble-mac-mini", name: "Mac mini",
                                 origin: .added)
        return LocalServerStatus(server: server, state: .running(version: nil), models: [
            LocalModel(serverID: server.id, modelID: "mlx-community/Qwen2.5-Coder-7B-Instruct-4bit", tools: .yes),
            LocalModel(serverID: server.id, modelID: "mlx-community/Llama-3.2-3B-Instruct-4bit"),
            LocalModel(serverID: server.id, modelID: "mlx-community/Mistral-Small-3.1-24B-Instruct-4bit"),
        ])
    }

    /// What OpenCode's config holds for `macMini`: the first two models.
    static let macMiniEntry: [String: Set<String>] = ["ensemble-mac-mini": ["mlx-community/Qwen2.5-Coder-7B-Instruct-4bit",
                                                                              "mlx-community/Llama-3.2-3B-Instruct-4bit"]]

    /// The test that found `macMini`'s first model calls tools.
    static let macMiniTest = SavedToolTest(serverID: "ensemble-mac-mini", modelID: "mlx-community/Qwen2.5-Coder-7B-Instruct-4bit",
                                           result: .yes, detail: "Called the test tool, so agents can use it.",
                                           checked: Date(timeIntervalSince1970: 1_795_000_000))

    /// An added server on the network that does not answer.
    static var studioAway: LocalServerStatus {
        LocalServerStatus(server: LocalServer(.lmStudio, root: URL(string: "http://studio.local:1234")!, id: "ensemble-studio",
                                              name: "Studio", origin: .added),
                          state: .notRunning)
    }

    /// The engine's list for `macMini`'s entry.
    static var macMiniEngineModels: [ModelInfo] {
        macMini.models.prefix(2).map { ModelInfo(ref: $0.ref, name: $0.modelID, providerName: "Mac mini", contextLimit: 32768, supportsTools: true) }
    }

    /// The entry OpenCode's config would get for `macMini`, as the page offers it to paste.
    static var macMiniSnippet: String {
        OpenCodeProviderConfig(fileURL: URL(fileURLWithPath: "/nonexistent/opencode.json"))
            .snippet(for: ProviderEntry(server: macMini.server, models: Array(macMini.models.prefix(1))))
    }
}
