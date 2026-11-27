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
}
