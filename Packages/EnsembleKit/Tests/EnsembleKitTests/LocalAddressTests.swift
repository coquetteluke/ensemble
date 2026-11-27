import Foundation
import Testing
@testable import EnsembleKit

@Suite struct LocalAddressTests {
    @Test func loopbackAndAllInterfacesAreThisMac() {
        for host in ["localhost", "LOCALHOST", "localhost.", "api.localhost", "127.0.0.1", "127.8.9.10", "::1", "[::1]",
                     "0:0:0:0:0:0:0:1", "0.0.0.0", "::", "::ffff:127.0.0.1"] {
            #expect(LocalAddress.reach(ofHost: host) == .thisMac, "\(host)")
        }
    }

    @Test func privateRangesTailscaleAndLocalNamesAreThePrivateNetwork() {
        let hosts = [
            // Private IPv4 ranges, edge to edge.
            "10.0.0.0", "10.255.255.255", "172.16.0.1", "172.31.255.255", "192.168.0.1", "192.168.255.254",
            // Link-local, and the shared range Tailscale hands out.
            "169.254.10.1", "100.64.0.0", "100.100.100.100", "100.127.255.255",
            // IPv6: link-local (with and without an interface), unique local, Tailscale, IPv4 written as IPv6.
            "fe80::1", "fe80::1%en0", "febf::1", "fc00::1", "fd12:3456:789a::1", "fd7a:115c:a1e0::1", "::ffff:192.168.1.20",
            // Names that only resolve at home or on the tailnet.
            "studio.local", "Mac-mini.local.", "mac.tail1234.ts.net", "nas.home.arpa", "llm.internal", "studio", "mac-mini",
        ]
        for host in hosts {
            #expect(LocalAddress.reach(ofHost: host) == .privateNetwork, "\(host)")
        }
    }

    @Test func everythingElseIsPublic() {
        let hosts = [
            // Just outside each private range.
            "9.255.255.255", "11.0.0.1", "172.15.255.255", "172.32.0.1", "192.167.1.1", "192.169.0.1", "169.253.1.1",
            "100.63.255.255", "100.128.0.0", "0.0.0.1", "126.255.255.255", "128.0.0.1", "8.8.8.8",
            "2001:4860:4860::8888", "::ffff:8.8.8.8", "fe7f::1", "fec0::1", "fbff::1", "fe00::1", "::2",
            // Public names, and names that only look local.
            "api.openai.com", "ollama.com", "opencode.ai", "localhost.evil.com", "local.com", "ts.net", "x.mylocal",
            "127.0.0.1.evil.com", "notlocalhost.com", "home.arpa.example.org",
            // Addresses spelled a way the system may read as something else.
            "127.1", "2130706433", "134744072", "0x7f.0.0.1", "0x7f000001", "0177.0.0.1", "127.0.0.01", "1.2.3", "256.1.1.1",
            "127.0.0.1.", "1.2.3.4.5",
            // Not hosts.
            "", " ", "a b", "exa mple.local", "名前", "[", "::g",
        ]
        for host in hosts {
            #expect(LocalAddress.reach(ofHost: host) == nil, "\(host)")
            #expect(!LocalAddress.isLocal(host: host), "\(host)")
        }
    }

    @Test func aBaseAddressIsLocalByItsHostOnly() {
        for text in ["http://127.0.0.1:11434/v1", "http://localhost:1234/v1", "http://[::1]:8080/v1", "http://0.0.0.0:8000/v1",
                     "http://192.168.1.20:11434/v1", "http://100.101.102.103:1234/v1", "http://studio.local:1234/v1",
                     "https://mac.tail1234.ts.net/v1", "HTTP://LOCALHOST:1/v1", " http://127.0.0.1:11434/v1\n"] {
            #expect(LocalAddress.isLocal(baseURL: text), "\(text)")
        }
        for text in ["https://api.openai.com/v1", "https://opencode.ai/inference/openai/v1", "http://127.0.0.1.evil.com/v1",
                     "http://localhost@evil.com/v1", "http://evil.com/127.0.0.1", "http://evil.com/?host=localhost",
                     "127.0.0.1:1234/v1", "ftp://127.0.0.1/", "file:///tmp/localhost", "", "   ", "not a url"] {
            #expect(!LocalAddress.isLocal(baseURL: text), "\(text)")
        }
        #expect(!LocalAddress.isLocal(baseURL: nil))
        #expect(LocalAddress.reach(of: URL(string: "http://127.0.0.1:11434")!) == .thisMac)
        #expect(LocalAddress.reach(of: URL(string: "http://10.0.0.7:11434")!) == .privateNetwork)
        #expect(LocalAddress.reach(of: URL(string: "https://example.com")!) == nil)
    }

    @Test func aTypedAddressBecomesAServerRoot() {
        let cases: [(String, String?)] = [
            ("127.0.0.1:11434", "http://127.0.0.1:11434"),
            ("http://127.0.0.1:11434/v1", "http://127.0.0.1:11434"),
            ("http://127.0.0.1:11434/v1/", "http://127.0.0.1:11434"),
            ("http://127.0.0.1:1234/api/v0", "http://127.0.0.1:1234"),
            ("http://127.0.0.1:1234/api/v1/models", "http://127.0.0.1:1234"),
            ("http://localhost:8080/v1/chat/completions", "http://localhost:8080"),
            ("  localhost:1234  ", "http://localhost:1234"),
            ("HTTPS://studio.local/v1?x=1#top", "https://studio.local"),
            ("http://192.168.1.20:11434/api", "http://192.168.1.20:11434"),
            ("http://192.168.1.20:8080/ollama/v1", "http://192.168.1.20:8080/ollama"),
            ("http://[::1]:11434/v1", "http://[::1]:11434"),
            ("http://user:secret@10.0.0.2:8000/v1", "http://10.0.0.2:8000"),
            ("ftp://127.0.0.1", nil), ("", nil), ("   ", nil), ("http://", nil), ("two words", nil), ("file:///tmp", nil),
        ]
        for (typed, root) in cases {
            #expect(LocalAddress.root(fromTyped: typed)?.absoluteString == root, "\(typed)")
        }
    }
}

/// "On this Mac" in the model picker is decided by the same address rule the probe asks by.
@Suite struct LocalBillingRulesTests {
    private func billing(_ baseURL: String?, providerID: String? = nil, modelID: String? = nil, cost: JSONValue? = nil) -> ModelBilling {
        ModelBillingRules.billing(integrationID: providerID ?? "custom", integration: nil, baseURL: baseURL, apiKey: "", cost: cost,
                                  providerID: providerID, modelID: modelID)
    }

    @Test func aModelOnThisMacOrTheUsersNetworkIsLocal() {
        for address in ["http://127.0.0.1:11434/v1", "http://localhost:1234/v1", "http://[::1]:8080/v1", "http://0.0.0.0:8000/v1",
                        "http://192.168.1.20:11434/v1", "http://10.1.2.3:8080/v1", "http://172.20.0.4:5001/v1",
                        "http://100.101.102.103:1234/v1", "http://studio.local:1234/v1", "https://mac.tail1234.ts.net/v1"] {
            #expect(billing(address) == .local, "\(address)")
        }
    }

    @Test func aModelSomewhereElseIsNotLocal() {
        for address in ["https://api.openai.com/v1", "https://ollama.com/v1", "http://127.0.0.1.evil.com/v1", "http://8.8.8.8:11434/v1",
                        "http://172.32.0.1:8080/v1", "http://100.128.0.1:1234/v1", "127.0.0.1:1234/v1", ""] {
            #expect(billing(address) == .apiKey, "\(address)")
        }
        #expect(billing(nil) == .apiKey)
        // The rules after the address still apply to a public one.
        #expect(billing("https://opencode.ai/inference/openai/v1", cost: [["input": 0, "output": 0]]) == .free)
    }

    @Test func ollamaCloudModelsAreNotOnThisMac() {
        let ollama = "http://127.0.0.1:11434/v1"
        for id in ["gpt-oss:120b-cloud", "glm-4.6:cloud", "qwen3-coder:480b-cloud", "kimi-k2:1T-CLOUD", "library/deepseek-v3.1:671b-cloud"] {
            #expect(LocalModel.isOllamaCloudID(id), "\(id)")
            #expect(billing(ollama, providerID: "ollama", modelID: id) == .apiKey, "\(id)")
        }
        // The tag decides, and only for Ollama: `cloud` in a name, or in another runtime, is just a name.
        for id in ["qwen2.5-coder:7b", "cloud-coder:7b", "mycloud:latest", "gpt-oss-cloud", "llama3:cloudy", "qwen2.5-coder"] {
            #expect(!LocalModel.isOllamaCloudID(id), "\(id)")
            #expect(billing(ollama, providerID: "ollama", modelID: id) == .local, "\(id)")
        }
        #expect(billing("http://127.0.0.1:1234/v1", providerID: "lmstudio", modelID: "some/model:cloud") == .local)
        #expect(billing(ollama) == .local)
    }

    @Test func theCapturedOllamaListIsAllLocal() throws {
        struct List: Decodable { let data: [Entry] }
        struct Entry: Decodable { let id: String; let providerID: String; let settings: JSONValue?; let cost: JSONValue? }
        let entries = try Fixtures.decode(List.self, "models-local.json").data
        #expect(entries.map(\.id) == ["qwen2.5-coder:3b-base", "qwen2.5-coder:7b", "qwen2.5-coder:7b-base"])
        for entry in entries {
            let kind = ModelBillingRules.billing(integrationID: entry.providerID, integration: nil,
                                                 baseURL: entry.settings?["baseURL"]?.stringValue, apiKey: entry.settings?["apiKey"]?.stringValue,
                                                 cost: entry.cost, providerID: entry.providerID, modelID: entry.id)
            #expect(kind == .local, "\(entry.id)")
        }
    }

    @Test func theEnginesBillingMapSeparatesLocalLanAndCloud() async throws {
        let models = """
        {"location":{"directory":"/tmp"},"data":[
        {"id":"qwen2.5-coder:7b","providerID":"ollama","name":"qwen2.5-coder:7b","settings":{"apiKey":"","baseURL":"http://127.0.0.1:11434/v1","provider":"ollama"},"cost":[]},
        {"id":"gpt-oss:120b-cloud","providerID":"ollama","name":"gpt-oss:120b-cloud","settings":{"apiKey":"","baseURL":"http://127.0.0.1:11434/v1","provider":"ollama"},"cost":[]},
        {"id":"llama-3.3-70b","providerID":"studio","name":"Llama","settings":{"apiKey":"local","baseURL":"http://192.168.1.20:8080/v1"},"cost":[]},
        {"id":"mini","providerID":"tailnet","name":"Mini","settings":{"apiKey":"local","baseURL":"http://100.101.102.103:1234/v1"},"cost":[]},
        {"id":"far","providerID":"hosted","name":"Far","settings":{"apiKey":"k","baseURL":"https://llm.example.com/v1"},"cost":[]}]}
        """
        let host = "stub-\(UUID().uuidString.lowercased()).test"
        StubURLProtocol.register(host: host) { request in
            switch request.url.path {
            case "/api/model": (200, models)
            default: (200, #"{"location":{"directory":"/tmp"},"data":[]}"#)
            }
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let client = OpenCodeClient(baseURL: URL(string: "http://\(host):4096")!, password: "secret", configuration: configuration)
        let map = try await client.modelBilling()
        #expect(map == ["ollama/qwen2.5-coder:7b": .local, "ollama/gpt-oss:120b-cloud": .apiKey, "studio/llama-3.3-70b": .local,
                        "tailnet/mini": .local, "hosted/far": .apiKey])
    }
}
