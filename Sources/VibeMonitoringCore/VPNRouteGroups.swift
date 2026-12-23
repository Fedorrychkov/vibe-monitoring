import Foundation

public enum VPNRouteGroup: String, Codable, Sendable, CaseIterable {
    case ordinary, restricted
}

/// Membership is an allowlist. Neither the order nor the displayed name of a server grants access.
public struct VPNRouteGroups: Codable, Sendable {
    private var ordinary = Set<String>()
    private var restricted = Set<String>()

    public func group(for id: String) -> VPNRouteGroup? {
        guard ordinary.contains(id) != restricted.contains(id) else { return nil }
        return ordinary.contains(id) ? .ordinary : .restricted
    }

    /// The full VLESS and Happ feeds share a token. Never rewrite a third-party query or RU Direct link.
    public static func feeds(for url: URL) -> (links: URL, profiles: URL)? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "https", parts.host?.isEmpty == false, parts.user == nil,
              parts.password == nil, parts.fragment == nil,
              parts.percentEncodedPath.range(of: #"^/vpn/sub/[A-Za-z0-9_-]{43}$"#, options: .regularExpression) != nil
        else { return nil }
        let query = parts.queryItems ?? []
        guard query.count <= 1, query.allSatisfy({ $0.name == "format" && ($0.value == "vless" || $0.value == "xray") }) else { return nil }
        parts.queryItems = [URLQueryItem(name: "format", value: "vless")]
        guard let links = parts.url else { return nil }
        parts.queryItems = [URLQueryItem(name: "format", value: "xray")]
        guard let profiles = parts.url else { return nil }
        return (links, profiles)
    }

    // libXray flattens VLESS settings and renames TCP to raw. Compare the authenticated endpoint,
    // then require an unambiguous single-server profile identical to the balancer member.
    private struct Endpoint: Hashable {
        let host: String, port: Int, user: UUID, transport: String, security: String
        init?(_ node: VPNNode) {
            guard node.kind == "vless", let value = try? node.validatedOutbound(),
                  let settings = value["settings"] as? [String: Any],
                  let stream = value["streamSettings"] as? [String: Any],
                  let security = stream["security"] as? String else { return nil }
            let users = (settings["vnext"] as? [[String: Any]])?.first?["users"] as? [[String: Any]]
            guard users == nil || users?.count == 1,
                  let id = (users?.first ?? settings)["id"] as? String, let user = UUID(uuidString: id) else { return nil }
            let network = stream["network"] as? String ?? "tcp"
            transport = network == "raw" ? "tcp" : network == "splithttp" ? "xhttp" : network
            self.user = user
            self.security = security
            host = node.host.lowercased()
            port = node.port
        }
    }

    /// Only read membership. The JSON profile never supplies tunnel configuration, DNS or rules.
    public init?(profiles data: Data, nodes: [VPNNode]) {
        typealias Object = [String: Any]
        guard data.count <= 4 * 1024 * 1024,
              let profiles = try? JSONSerialization.jsonObject(with: data) as? [Object],
              (1...202).contains(profiles.count) else { return nil }
        var singles = [Endpoint: [String]]()
        var pools = [VPNRouteGroup: Set<String>]()
        for profile in profiles {
            guard let routing = profile["routing"] as? Object,
                  let outbounds = profile["outbounds"] as? [Object], outbounds.count <= 201 else { return nil }
            let proxies = outbounds.filter { ($0["tag"] as? String)?.hasPrefix("proxy-") == true }
            guard !proxies.isEmpty else { return nil }
            if routing["balancers"] == nil {
                guard proxies.count == 1 else { return nil }
                if let node = try? VPNNode(outbound: proxies[0], index: 0), let key = Endpoint(node) {
                    singles[key, default: []].append(node.id)
                }
                continue
            }
            guard let name = profile["remarks"] as? String,
                  let balancers = routing["balancers"] as? [Object], balancers.count == 1,
                  balancers[0]["tag"] as? String == "auto", balancers[0]["selector"] as? [String] == ["proxy-"],
                  (balancers[0]["strategy"] as? Object)?["type"] as? String == "leastPing",
                  let rules = routing["rules"] as? [Object], rules.contains(where: { $0["balancerTag"] as? String == "auto" })
            else { return nil }
            let group: VPNRouteGroup
            if name.hasPrefix("🚀") { group = .ordinary }
            else if name.unicodeScalars.first?.value == 0x1F6E1 { group = .restricted } // shield with or without variation selector
            else { return nil }
            guard pools[group] == nil else { return nil }
            pools[group] = Set(proxies.compactMap { try? VPNNode(outbound: $0, index: 0).id })
        }
        guard !pools.isEmpty else { return nil }
        let local = Dictionary(grouping: nodes, by: Endpoint.init)
        for (key, members) in local {
            guard let key, members.count == 1, let matches = singles[key], matches.count == 1 else { continue }
            if pools[.ordinary]?.contains(matches[0]) == true { ordinary.insert(members[0].id) }
            if pools[.restricted]?.contains(matches[0]) == true { restricted.insert(members[0].id) }
        }
        guard nodes.contains(where: { group(for: $0.id) != nil }) else { return nil }
    }
}
