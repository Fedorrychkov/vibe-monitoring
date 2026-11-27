import Darwin
import Foundation

/// Where matching traffic goes.
public enum VPNRoute: String, Codable, Sendable, CaseIterable {
    case vpn, direct

    public var title: String { self == .vpn ? "Through VPN" : "Direct" }
}

/// One user-facing rule: a site (a domain plus the other domains it loads from) or an IP network.
public struct VPNRoutingEntry: Codable, Sendable, Identifiable, Equatable {
    public enum Kind: String, Codable, Sendable { case site, network }

    public var id: UUID
    public var kind: Kind
    /// Normalized ASCII domain (`sberbank.ru`) or CIDR (`10.0.0.0/8`).
    public var value: String
    /// Other domains the site needs: API hosts, CDNs, sign-in pages. Subdomains are always included.
    public var related: [String]
    public var route: VPNRoute
    public var enabled: Bool

    public init(id: UUID = UUID(), kind: Kind, value: String, related: [String] = [], route: VPNRoute, enabled: Bool = true) {
        self.id = id; self.kind = kind; self.value = value; self.related = related; self.route = route; self.enabled = enabled
    }

    /// Accepts a pasted link, a host, `*.host`, an IP address or a CIDR.
    public static func parse(_ input: String, route: VPNRoute) throws -> VPNRoutingEntry {
        if let network = VPNRoutingNetwork.normalize(input) {
            return VPNRoutingEntry(kind: .network, value: network, route: route)
        }
        return VPNRoutingEntry(kind: .site, value: try VPNRoutingDomain.normalize(input), route: route)
    }

    /// Every domain the entry covers, main domain first.
    public var domains: [String] { kind == .site ? [value] + related.filter { $0 != value } : [] }
}

public enum VPNRoutingError: Error, LocalizedError, Equatable {
    case invalidDomain(String), tooManyEntries

    public var errorDescription: String? {
        switch self {
        case .invalidDomain(let text): return "“\(text)” is not a site address, IP address or network."
        case .tooManyEntries: return "Too many routing rules. Remove some before adding more."
        }
    }
}

public struct VPNRoutingDecision: Equatable, Sendable {
    public var route: VPNRoute
    /// The entry that decided, nil when the default route applies.
    public var entryID: UUID?
    public var matched: String?
}

/// The whole routing setup: a default route plus exceptions.
/// "Everything through VPN except…" is `defaultRoute = .vpn`; "only these through VPN" is `.direct`.
public struct VPNRoutingRules: Codable, Sendable, Equatable {
    public static let maximumEntries = 500
    public static let maximumDomainsPerEntry = 200

    public var defaultRoute: VPNRoute
    public var entries: [VPNRoutingEntry]

    public init(defaultRoute: VPNRoute = .vpn, entries: [VPNRoutingEntry] = []) {
        self.defaultRoute = defaultRoute; self.entries = entries
    }

    /// True when no traffic can leave outside the VPN; the tunnel then keeps its proxy-only configuration.
    public var isFullTunnel: Bool { defaultRoute == .vpn && !active.contains { $0.route == .direct } }

    public var active: [VPNRoutingEntry] { entries.filter(\.enabled) }

    /// Adds or replaces the rule for the same value, keeping its related domains.
    public mutating func upsert(_ entry: VPNRoutingEntry) throws {
        if let index = entries.firstIndex(where: { $0.kind == entry.kind && $0.value == entry.value }) {
            var merged = entry
            merged.id = entries[index].id
            merged.related = Array(NSOrderedSet(array: entries[index].related + entry.related)) as? [String] ?? entry.related
            entries[index] = merged
        } else {
            guard entries.count < Self.maximumEntries else { throw VPNRoutingError.tooManyEntries }
            entries.append(entry)
        }
    }

    /// Same answer the tunnel gives: the most specific enabled rule wins, otherwise the default route.
    public func decision(for input: String) -> VPNRoutingDecision {
        let fallback = VPNRoutingDecision(route: defaultRoute)
        if let address = VPNRoutingNetwork.address(input) {
            if address == VPNRoutingNetwork.address(VPNTunnelConfiguration.healthCheckHost) { return VPNRoutingDecision(route: .vpn) }
            let match = active.filter { $0.kind == .network }
                .compactMap { entry in VPNRoutingNetwork.prefix(entry.value, contains: address).map { (entry, $0) } }
                .max { $0.1 < $1.1 }
            return match.map { VPNRoutingDecision(route: $0.0.route, entryID: $0.0.id, matched: $0.0.value) } ?? fallback
        }
        guard let host = try? VPNRoutingDomain.normalize(input) else { return fallback }
        var best: (VPNRoutingEntry, String)?
        for entry in active where entry.kind == .site {
            for domain in entry.domains where host == domain || host.hasSuffix("." + domain) {
                if best == nil || domain.count > best!.1.count { best = (entry, domain) }
            }
        }
        return best.map { VPNRoutingDecision(route: $0.0.route, entryID: $0.0.id, matched: $0.1) } ?? fallback
    }

    /// Xray routing rules, most specific first so nested exceptions (`a.com` direct, `x.a.com` VPN) work.
    func xrayRules(inbound: String, proxy: String, direct: String) -> [[String: Any]] {
        var domainRules: [(String, VPNRoute)] = []
        var seen = Set<String>()
        for entry in active where entry.kind == .site {
            for domain in entry.domains.prefix(Self.maximumDomainsPerEntry + 1) where seen.insert(domain).inserted {
                domainRules.append((domain, entry.route))
            }
        }
        domainRules.sort { ($0.0.split(separator: ".").count, $1.0) > ($1.0.split(separator: ".").count, $0.0) }
        var rules: [[String: Any]] = []
        func tag(_ route: VPNRoute) -> String { route == .vpn ? proxy : direct }
        // Group consecutive domains with the same route to keep the rule count small.
        for (domain, route) in domainRules {
            if var last = rules.last, last["outboundTag"] as? String == tag(route), var list = last["domain"] as? [String] {
                list.append("domain:" + domain)
                last["domain"] = list
                rules[rules.count - 1] = last
            } else {
                rules.append(["type": "field", "inboundTag": [inbound], "domain": ["domain:" + domain], "outboundTag": tag(route)])
            }
        }
        let networks = active.filter { $0.kind == .network }
            .sorted { VPNRoutingNetwork.prefixLength($0.value) > VPNRoutingNetwork.prefixLength($1.value) }
        for entry in networks {
            rules.append(["type": "field", "inboundTag": [inbound], "ip": [entry.value], "outboundTag": tag(entry.route)])
        }
        return rules
    }

    public func encoded() throws -> Data { try JSONEncoder().encode(self) }

    /// Rejects oversized or malformed input so a tampered preference cannot reach the tunnel.
    public static func decode(_ data: Data) throws -> VPNRoutingRules {
        guard data.count <= 512 * 1024 else { throw VPNError.invalidConfiguration }
        let value = try JSONDecoder().decode(Self.self, from: data)
        guard value.entries.count <= maximumEntries else { throw VPNError.invalidConfiguration }
        for entry in value.entries {
            guard entry.related.count <= maximumDomainsPerEntry else { throw VPNError.invalidConfiguration }
            switch entry.kind {
            case .site:
                for domain in entry.domains where (try? VPNRoutingDomain.normalize(domain)) != domain {
                    throw VPNError.invalidConfiguration
                }
            case .network:
                guard entry.related.isEmpty, VPNRoutingNetwork.normalize(entry.value) == entry.value else {
                    throw VPNError.invalidConfiguration
                }
            }
        }
        return value
    }
}

public enum VPNRoutingDomain {
    /// `https://www.Sberbank.ru/ru/person?x=1` → `sberbank.ru`; `госуслуги.рф` → `xn--c1aapkosapc.xn--p1ai`.
    public static func normalize(_ input: String) throws -> String {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().precomposedStringWithCanonicalMapping
        let original = text
        if let scheme = text.range(of: "://") { text = String(text[scheme.upperBound...]) }
        text = String(text.prefix { !"/?#".contains($0) })
        if let at = text.lastIndex(of: "@") { text = String(text[text.index(after: at)...]) }
        if let colon = text.lastIndex(of: ":"), text[text.index(after: colon)...].allSatisfy(\.isNumber) {
            text = String(text[..<colon])
        }
        if text.hasPrefix("*.") { text.removeFirst(2) }
        if text.hasPrefix(".") { text.removeFirst() }
        if text.hasSuffix(".") { text.removeLast() }
        if text.hasPrefix("www."), text.split(separator: ".").count > 2 { text.removeFirst(4) }
        var labels: [String] = []
        for label in text.split(separator: ".", omittingEmptySubsequences: false) {
            guard label.unicodeScalars.count <= 63 else { throw VPNRoutingError.invalidDomain(original) }
            let ascii = label.allSatisfy(\.isASCII) ? String(label) : Punycode.encode(String(label)).map { "xn--" + $0 }
            guard let ascii, (1...63).contains(ascii.count), !ascii.hasPrefix("-"), !ascii.hasSuffix("-"),
                  ascii.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else {
                throw VPNRoutingError.invalidDomain(original)
            }
            labels.append(ascii)
        }
        let result = labels.joined(separator: ".")
        guard labels.count >= 2 || result == "localhost", result.count <= 253,
              !(labels.last?.allSatisfy(\.isNumber) ?? true) else { throw VPNRoutingError.invalidDomain(original) }
        return result
    }
}

public enum VPNRoutingNetwork {
    /// `10.0.0.1` → `10.0.0.1/32`, `10.1.2.3/8` → `10.0.0.0/8`; nil for anything that is not an address.
    public static func normalize(_ input: String) -> String? {
        let parts = input.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "/", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), var bytes = address(String(parts[0])) else { return nil }
        let maximum = bytes.count * 8
        let length: Int
        if parts.count == 2 { guard let value = Int(parts[1]), (0...maximum).contains(value) else { return nil }; length = value }
        else { length = maximum }
        for index in bytes.indices {
            let keep = max(0, min(8, length - index * 8))
            bytes[index] &= keep == 0 ? 0 : UInt8(truncatingIfNeeded: 0xff << (8 - keep))
        }
        return "\(format(bytes))/\(length)"
    }

    static func address(_ text: String) -> [UInt8]? {
        var v4 = in_addr(), v6 = in6_addr()
        if text.withCString({ inet_pton(AF_INET, $0, &v4) }) == 1 { return withUnsafeBytes(of: &v4) { Array($0) } }
        if text.withCString({ inet_pton(AF_INET6, $0, &v6) }) == 1 { return withUnsafeBytes(of: &v6) { Array($0) } }
        return nil
    }

    static func prefixLength(_ cidr: String) -> Int { Int(cidr.split(separator: "/").last ?? "") ?? 0 }

    /// Prefix length when `cidr` contains `address`, nil otherwise.
    static func prefix(_ cidr: String, contains address: [UInt8]) -> Int? {
        let parts = cidr.split(separator: "/")
        guard parts.count == 2, let network = Self.address(String(parts[0])), network.count == address.count,
              let length = Int(parts[1]) else { return nil }
        for index in network.indices {
            let keep = max(0, min(8, length - index * 8))
            let mask: UInt8 = keep == 0 ? 0 : UInt8(truncatingIfNeeded: 0xff << (8 - keep))
            if network[index] & mask != address[index] & mask { return nil }
        }
        return length
    }

    private static func format(_ bytes: [UInt8]) -> String {
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        let family = bytes.count == 4 ? AF_INET : AF_INET6
        _ = bytes.withUnsafeBytes { inet_ntop(family, $0.baseAddress, &buffer, socklen_t(buffer.count)) }
        return String(cString: buffer)
    }
}

/// RFC 3492 encoder for internationalized labels.
enum Punycode {
    static func encode(_ input: String) -> String? {
        let scalars = input.unicodeScalars.map(\.value)
        var output = scalars.filter { $0 < 0x80 }.map { Character(Unicode.Scalar($0)!) }
        let basic = output.count
        var handled = basic
        if basic > 0 { output.append("-") }
        var n: UInt32 = 0x80, delta: UInt32 = 0, bias: UInt32 = 72
        func digit(_ d: UInt32) -> Character { Character(Unicode.Scalar(d < 26 ? d + 97 : d + 22)!) }
        func adapt(_ delta: UInt32, _ count: UInt32, _ first: Bool) -> UInt32 {
            var delta = first ? delta / 700 : delta / 2
            delta += delta / count
            var k: UInt32 = 0
            while delta > 455 { delta /= 35; k += 36 }
            return k + 36 * delta / (delta + 38)
        }
        while handled < scalars.count {
            guard let m = scalars.filter({ $0 >= n }).min() else { return nil }
            let (product, overflow) = (m - n).multipliedReportingOverflow(by: UInt32(handled + 1))
            guard !overflow else { return nil }
            delta += product
            n = m
            for c in scalars {
                if c < n { delta += 1 }
                if c == n {
                    var q = delta, k: UInt32 = 36
                    while true {
                        let t = k <= bias ? 1 : (k >= bias + 26 ? 26 : k - bias)
                        if q < t { break }
                        output.append(digit(t + (q - t) % (36 - t)))
                        q = (q - t) / (36 - t)
                        k += 36
                    }
                    output.append(digit(q))
                    bias = adapt(delta, UInt32(handled + 1), handled == basic)
                    delta = 0
                    handled += 1
                }
            }
            delta += 1
            n += 1
        }
        return String(output)
    }
}
