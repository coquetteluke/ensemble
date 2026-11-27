import Foundation

/// The one rule for "this address is on this Mac or on the user's own network".
///
/// Two things depend on it and must agree. `ModelBillingRules` files a model under "On this Mac" when its provider's
/// address is local, and `LocalRuntimeProbe` refuses to ask any address that is not: a model list is only ever
/// fetched from this Mac or a private network.
///
/// A host that is not clearly local counts as public. Odd spellings of an IP address (`127.1`, `0x7f.0.0.1`, a bare
/// number) are not accepted as local, because the system may resolve them to anything.
public enum LocalAddress {
    /// Where a local address is.
    public enum Reach: Hashable, Sendable {
        /// Loopback, or `0.0.0.0`, which a server means as "every interface of this Mac".
        case thisMac
        /// A private range, a link-local address, a Tailscale address, or a name that only resolves on the local
        /// network or the user's tailnet.
        case privateNetwork
    }

    /// Name endings that never leave the user's own network: Bonjour (`.local`), loopback names (`.localhost`),
    /// Tailscale's MagicDNS (`.ts.net`), and the endings reserved for home and private networks.
    static let privateSuffixes = ["local", "localhost", "ts.net", "home.arpa", "internal"]

    /// Where `host` is, or nil when it is, or may be, on the public internet. `host` is a name or an IP address as
    /// `URL.host` gives it: no port, IPv6 with or without brackets.
    public static func reach(ofHost host: String) -> Reach? {
        var text = host.trimmingCharacters(in: .whitespaces).lowercased()
        if text.hasPrefix("["), text.hasSuffix("]") { text = String(text.dropFirst().dropLast()) }
        // An IPv6 zone (`fe80::1%en0`) names the interface, not the address.
        if text.contains(":"), let percent = text.firstIndex(of: "%") { text = String(text[..<percent]) }
        guard !text.isEmpty else { return nil }

        if let bytes = ipv4(text) { return reach(ofIPv4: bytes) }
        if let bytes = ipv6(text) { return reach(ofIPv6: bytes) }
        // Anything else made only of digits, dots and colons is an address spelled a way this rule does not read.
        guard text.contains(where: \.isLetter), !text.contains(":") else { return nil }
        guard text.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "." || $0 == "_") }) else { return nil }
        if text.hasPrefix("0x") { return nil }
        // A name may end in the dot of the DNS root (`studio.local.`).
        if text.hasSuffix(".") { text.removeLast() }
        guard !text.isEmpty, !text.hasSuffix(".") else { return nil }

        if text == "localhost" || text.hasSuffix(".localhost") { return .thisMac }
        if privateSuffixes.contains(where: { text.hasSuffix("." + $0) }) { return .privateNetwork }
        // A name without a dot (`studio`, `mac-mini`) is only found on the local network or the tailnet.
        if !text.contains(".") { return .privateNetwork }
        return nil
    }

    /// True when `host` is on this Mac or on a private network.
    public static func isLocal(host: String) -> Bool { reach(ofHost: host) != nil }

    /// Where the server at `url` is, or nil for a public address or a URL without a host.
    public static func reach(of url: URL) -> Reach? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", let host = url.host else { return nil }
        return reach(ofHost: host)
    }

    /// True when `url` is an `http` or `https` address on this Mac or on a private network.
    public static func isLocal(_ url: URL) -> Bool { reach(of: url) != nil }

    /// True when a provider's base address (`http://127.0.0.1:11434/v1`) is local. Nil, empty and unreadable
    /// addresses are not.
    public static func isLocal(baseURL: String?) -> Bool {
        guard let text = baseURL?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty, let url = URL(string: text) else { return false }
        return isLocal(url)
    }

    /// The root of a server from what a person types or a provider's base address: `http://` is added when no scheme
    /// is given, and `/v1`, `/api`, `/api/v0`, `/api/v1`, `/chat/completions` and `/models` endings, the query and
    /// trailing slashes are dropped. Nil for anything that is not an `http` or `https` address with a host.
    public static func root(fromTyped typed: String) -> URL? {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(" ") else { return nil }
        if !text.contains("://") { text = "http://" + text }
        guard var parts = URLComponents(string: text), let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = parts.host, !host.isEmpty else { return nil }
        parts.scheme = scheme
        parts.query = nil
        parts.fragment = nil
        parts.user = nil
        parts.password = nil
        var path = parts.path
        while path.hasSuffix("/") { path.removeLast() }
        var stripped = true
        while stripped {
            stripped = false
            for ending in ["/chat/completions", "/models", "/api/v1", "/api/v0", "/v1", "/api"] where path.lowercased().hasSuffix(ending) {
                path.removeLast(ending.count)
                while path.hasSuffix("/") { path.removeLast() }
                stripped = true
            }
        }
        parts.path = path
        return parts.url
    }

    // MARK: Addresses

    static func reach(ofIPv4 bytes: [UInt8]) -> Reach? {
        switch (bytes[0], bytes[1]) {
        case (127, _): return .thisMac
        case (0, 0) where bytes[2] == 0 && bytes[3] == 0: return .thisMac
        case (10, _): return .privateNetwork
        case (172, 16...31): return .privateNetwork
        case (192, 168): return .privateNetwork
        case (169, 254): return .privateNetwork
        // 100.64.0.0/10: shared address space, which Tailscale gives its devices.
        case (100, 64...127): return .privateNetwork
        default: return nil
        }
    }

    static func reach(ofIPv6 bytes: [UInt8]) -> Reach? {
        // `::1` is loopback, and `::` is IPv6's `0.0.0.0`.
        if bytes.dropLast().allSatisfy({ $0 == 0 }), bytes[15] <= 1 { return .thisMac }
        // `::ffff:192.168.1.20`: an IPv4 address written as IPv6.
        if bytes[..<10].allSatisfy({ $0 == 0 }), bytes[10] == 0xff, bytes[11] == 0xff {
            return reach(ofIPv4: Array(bytes[12...]))
        }
        if bytes[0] == 0xfe, bytes[1] & 0xc0 == 0x80 { return .privateNetwork }
        // fc00::/7, unique local addresses. Tailscale's IPv6 addresses (fd7a:115c:a1e0::/48) are inside it.
        if bytes[0] & 0xfe == 0xfc { return .privateNetwork }
        return nil
    }

    /// The four parts of a dotted IPv4 address, each 0 to 255 in plain decimal. Nil for every other spelling.
    static func ipv4(_ text: String) -> [UInt8]? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var bytes: [UInt8] = []
        for part in parts {
            guard !part.isEmpty, part.count <= 3, part.allSatisfy({ $0.isASCII && $0.isNumber }),
                  part.count == 1 || part.first != "0", let value = UInt8(part) else { return nil }
            bytes.append(value)
        }
        return bytes
    }

    /// The sixteen bytes of an IPv6 address, as the system reads it.
    static func ipv6(_ text: String) -> [UInt8]? {
        guard text.contains(":") else { return nil }
        var address = in6_addr()
        guard inet_pton(AF_INET6, text, &address) == 1 else { return nil }
        return withUnsafeBytes(of: &address) { Array($0) }
    }
}
