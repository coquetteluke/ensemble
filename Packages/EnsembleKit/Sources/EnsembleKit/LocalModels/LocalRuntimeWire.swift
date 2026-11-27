import Foundation

// The answers local runtimes give, as far as Ensemble reads them. Every field is read leniently: a field that is
// missing or has another type is nil and the entry is kept, because these programs change their answers between
// versions. Whether a list is the runtime's at all is decided from the entries (`LocalRuntimeProbe.entries`).

extension KeyedDecodingContainer {
    /// The value for `key`, or nil when it is missing, null or another type.
    func lenient<T: Decodable>(_ type: T.Type, _ key: Key) -> T? {
        try? decodeIfPresent(type, forKey: key)
    }
}

/// Ollama's own API. Shapes captured from Ollama 0.40.17 (`Fixtures/local/ollama-*.json`).
enum OllamaWire {
    /// `GET /api/version`.
    struct Version: Decodable {
        let version: String
    }

    /// `GET /api/tags`.
    struct Tags: Decodable {
        let models: [Wire.Lossy<Tag>]
    }

    struct Tag: Decodable {
        var name: String?
        var model: String?
        /// Bytes on disk. Larger than 32 bits for most models.
        var size: Int64?
        var digest: String?
        var details: Details?
        /// "completion", "tools", "insert", "vision", "thinking", "embedding". Versions before the list carried it
        /// leave it out; `POST /api/show` has it there.
        var capabilities: [String]?
        /// Set for a cloud model: the model and the server it really runs on.
        var remoteModel: String?
        var remoteHost: String?

        /// The id sessions use, which is `model`.
        var id: String { [model, name].compactMap { $0 }.first { !$0.isEmpty } ?? "" }

        enum CodingKeys: String, CodingKey {
            case name, model, size, digest, details, capabilities
            case remoteModel = "remote_model"
            case remoteHost = "remote_host"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = container.lenient(String.self, .name)
            model = container.lenient(String.self, .model)
            size = container.lenient(Int64.self, .size)
            digest = container.lenient(String.self, .digest)
            details = container.lenient(Details.self, .details)
            capabilities = container.lenient([String].self, .capabilities)
            remoteModel = container.lenient(String.self, .remoteModel)
            remoteHost = container.lenient(String.self, .remoteHost)
        }
    }

    struct Details: Decodable {
        var format: String?
        var family: String?
        var parameterSize: String?
        var quantizationLevel: String?
        /// The trained context. In the list on newer versions; older ones have it in `/api/show` only.
        var contextLength: Int?

        enum CodingKeys: String, CodingKey {
            case format, family
            case parameterSize = "parameter_size"
            case quantizationLevel = "quantization_level"
            case contextLength = "context_length"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            format = container.lenient(String.self, .format).flatMap { $0.isEmpty ? nil : $0 }
            family = container.lenient(String.self, .family).flatMap { $0.isEmpty ? nil : $0 }
            parameterSize = container.lenient(String.self, .parameterSize).flatMap { $0.isEmpty ? nil : $0 }
            quantizationLevel = container.lenient(String.self, .quantizationLevel).flatMap { $0.isEmpty ? nil : $0 }
            contextLength = container.lenient(Int.self, .contextLength)
        }
    }

    /// `GET /api/ps`: the models held in memory.
    struct Running: Decodable {
        let models: [Wire.Lossy<Loaded>]
    }

    struct Loaded: Decodable {
        var name: String?
        var model: String?
        /// The context the loaded copy runs with.
        var contextLength: Int?

        var id: String { [model, name].compactMap { $0 }.first { !$0.isEmpty } ?? "" }

        enum CodingKeys: String, CodingKey {
            case name, model
            case contextLength = "context_length"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = container.lenient(String.self, .name)
            model = container.lenient(String.self, .model)
            contextLength = container.lenient(Int.self, .contextLength)
        }
    }

    /// `POST /api/show`.
    struct Show: Decodable {
        /// The model's own parameters as text, one per line. Missing when it sets none.
        var parameters: String?
        var capabilities: [String]?
        var modelInfo: [String: JSONValue]?

        enum CodingKeys: String, CodingKey {
            case parameters, capabilities
            case modelInfo = "model_info"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            parameters = container.lenient(String.self, .parameters)
            capabilities = container.lenient([String].self, .capabilities)
            modelInfo = container.lenient([String: JSONValue].self, .modelInfo)
            // An answer with none of these is not a model description (an error object, another program).
            if parameters == nil, capabilities == nil, modelInfo == nil {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "not a model description"))
            }
        }
    }
}

/// LM Studio's REST API. `List` is `GET /api/v1/models`, the list the engine reads; its field names are the ones the
/// engine decodes plus those in LM Studio's documentation. `OlderList` is `GET /api/v0/models`, from the
/// documentation. Neither is a capture from a running LM Studio yet.
enum LMStudioWire {
    struct List: Decodable {
        let models: [Wire.Lossy<Model>]
    }

    struct Model: Decodable {
        /// "llm", "embedding".
        var type: String?
        var key: String
        var displayName: String?
        var architecture: String?
        var quantization: Quantization?
        var sizeBytes: Int64?
        var paramsString: String?
        var loadedInstances: [Instance]
        var maxContextLength: Int?
        var format: String?
        var capabilities: Capabilities?
        var hasVisionAdapter: Bool?

        enum CodingKeys: String, CodingKey {
            case type, key, architecture, quantization, format, capabilities
            case displayName = "display_name"
            case sizeBytes = "size_bytes"
            case paramsString = "params_string"
            case loadedInstances = "loaded_instances"
            case maxContextLength = "max_context_length"
            case hasVisionAdapter = "has_vision_adapter"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            key = try container.decode(String.self, forKey: .key)
            type = container.lenient(String.self, .type)
            displayName = container.lenient(String.self, .displayName)
            architecture = container.lenient(String.self, .architecture)
            quantization = container.lenient(Quantization.self, .quantization)
            sizeBytes = container.lenient(Int64.self, .sizeBytes)
            paramsString = container.lenient(String.self, .paramsString)
            loadedInstances = container.lenient([Wire.Lossy<Instance>].self, .loadedInstances)?.compactMap(\.value) ?? []
            maxContextLength = container.lenient(Int.self, .maxContextLength)
            format = container.lenient(String.self, .format)
            capabilities = container.lenient(Capabilities.self, .capabilities)
            hasVisionAdapter = container.lenient(Bool.self, .hasVisionAdapter)
        }
    }

    /// `{"name": "Q4_K_M", "bits_per_weight": 4}`, or just the name.
    struct Quantization: Decodable {
        var name: String?

        enum CodingKeys: String, CodingKey { case name }

        init(from decoder: Decoder) throws {
            if let text = try? decoder.singleValueContainer().decode(String.self) {
                name = text
            } else {
                name = try decoder.container(keyedBy: CodingKeys.self).lenient(String.self, .name)
            }
        }
    }

    struct Instance: Decodable {
        var config: Config?

        struct Config: Decodable {
            var contextLength: Int?

            enum CodingKeys: String, CodingKey { case contextLength = "context_length" }

            init(from decoder: Decoder) throws {
                contextLength = try decoder.container(keyedBy: CodingKeys.self).lenient(Int.self, .contextLength)
            }
        }

        enum CodingKeys: String, CodingKey { case config }

        init(from decoder: Decoder) throws {
            config = try decoder.container(keyedBy: CodingKeys.self).lenient(Config.self, .config)
        }
    }

    struct Capabilities: Decodable {
        var vision: Bool?
        var trainedForToolUse: Bool?

        enum CodingKeys: String, CodingKey {
            case vision
            case trainedForToolUse = "trained_for_tool_use"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            vision = container.lenient(Bool.self, .vision)
            trainedForToolUse = container.lenient(Bool.self, .trainedForToolUse)
        }
    }

    struct OlderList: Decodable {
        let data: [Wire.Lossy<OlderModel>]
    }

    struct OlderModel: Decodable {
        var id: String
        /// "llm", "vlm", "embeddings".
        var type: String?
        var arch: String?
        /// "gguf", "mlx".
        var compatibilityType: String?
        var quantization: String?
        /// "loaded", "not-loaded".
        var state: String?
        var maxContextLength: Int?
        var loadedContextLength: Int?
        var capabilities: [String]?

        enum CodingKeys: String, CodingKey {
            case id, type, arch, quantization, state, capabilities
            case compatibilityType = "compatibility_type"
            case maxContextLength = "max_context_length"
            case loadedContextLength = "loaded_context_length"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(String.self, forKey: .id)
            type = container.lenient(String.self, .type)
            arch = container.lenient(String.self, .arch)
            compatibilityType = container.lenient(String.self, .compatibilityType)
            quantization = container.lenient(String.self, .quantization)
            state = container.lenient(String.self, .state)
            maxContextLength = container.lenient(Int.self, .maxContextLength)
            loadedContextLength = container.lenient(Int.self, .loadedContextLength)
            capabilities = container.lenient([String].self, .capabilities)
        }
    }
}

/// The OpenAI-compatible list, `GET /v1/models`: `{"object": "list", "data": [{"id": "..."}]}`. Some servers add
/// their own fields: llama.cpp a `meta` and `owned_by: "llamacpp"`, vLLM `owned_by: "vllm"` and `max_model_len`.
enum OpenAIWire {
    struct List: Decodable {
        let data: [Wire.Lossy<Model>]
    }

    struct Model: Decodable {
        let id: String
        var ownedBy: String?
        /// llama.cpp: what the model file says about itself.
        var meta: LlamaCppWire.Meta?
        /// vLLM: the context it serves the model with.
        var maxModelLength: Int?

        enum CodingKeys: String, CodingKey {
            case id, meta
            case ownedBy = "owned_by"
            case maxModelLength = "max_model_len"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(String.self, forKey: .id)
            ownedBy = container.lenient(String.self, .ownedBy)
            meta = container.lenient(LlamaCppWire.Meta.self, .meta)
            maxModelLength = container.lenient(Int.self, .maxModelLength)
        }
    }
}

/// llama.cpp's `llama-server`, from its documentation (not captured here).
enum LlamaCppWire {
    /// `meta` in each `/v1/models` entry: `{"n_ctx_train": 131072, "n_params": 8030261312, "size": 4912898304, ...}`.
    struct Meta: Decodable {
        var trainedContext: Int?
        var parameters: Int64?
        var size: Int64?

        enum CodingKeys: String, CodingKey {
            case size
            case trainedContext = "n_ctx_train"
            case parameters = "n_params"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            trainedContext = container.lenient(Int.self, .trainedContext)
            parameters = container.lenient(Int64.self, .parameters)
            size = container.lenient(Int64.self, .size)
        }
    }

    /// `GET /props`: `{"default_generation_settings": {"n_ctx": 4096, ...}, "model_path": "...", "modalities":
    /// {"vision": false}, "build_info": "b6100-..."}`. An answer without `default_generation_settings` is not it.
    struct Props: Decodable {
        var context: Int?
        var vision: Bool?
        var build: String?

        enum CodingKeys: String, CodingKey {
            case modalities
            case settings = "default_generation_settings"
            case build = "build_info"
        }

        private struct Settings: Decodable {
            var context: Int?
            enum CodingKeys: String, CodingKey { case context = "n_ctx" }
            init(from decoder: Decoder) throws {
                context = try decoder.container(keyedBy: CodingKeys.self).lenient(Int.self, .context)
            }
        }

        private struct Modalities: Decodable {
            var vision: Bool?
            enum CodingKeys: String, CodingKey { case vision }
            init(from decoder: Decoder) throws {
                vision = try decoder.container(keyedBy: CodingKeys.self).lenient(Bool.self, .vision)
            }
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let settings = try container.decode(Settings.self, forKey: .settings)
            context = settings.context
            vision = container.lenient(Modalities.self, .modalities)?.vision
            build = container.lenient(String.self, .build).flatMap { $0.isEmpty ? nil : $0 }
        }
    }
}

/// KoboldCpp, from its API documentation (not captured here).
enum KoboldWire {
    /// `GET /api/extra/version`: `{"result": "KoboldCpp", "version": "1.79.1"}`.
    struct Version: Decodable {
        let result: String
        var version: String?

        enum CodingKeys: String, CodingKey { case result, version }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            result = try container.decode(String.self, forKey: .result)
            version = container.lenient(String.self, .version)
        }
    }

    /// `GET /api/extra/true_max_context_length`: `{"value": 8192}`.
    struct Value: Decodable {
        let value: Int
    }
}

/// text-generation-webui's OpenAI-compatible API, from its documentation (not captured here).
enum TextGenWire {
    /// `GET /v1/internal/model/info`: `{"model_name": "Qwen2.5-7B-Instruct-Q4_K_M.gguf", "lora_names": []}`.
    struct Info: Decodable {
        var modelName: String?

        enum CodingKeys: String, CodingKey {
            case modelName = "model_name"
            case loraNames = "lora_names"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            // The key has to be there, even as null: that is what makes the answer this program's.
            guard container.contains(.modelName) else {
                throw DecodingError.keyNotFound(CodingKeys.modelName, .init(codingPath: decoder.codingPath, debugDescription: "no model_name"))
            }
            modelName = container.lenient(String.self, .modelName)
        }
    }
}
