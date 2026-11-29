import Foundation
import Darwin
import NetworkExtension

public enum VPNTunnelConfiguration {
    // A fixed IP route keeps the probe inside the proxy even when TLS SNI is unavailable.
    public static let healthCheckHost = "1.1.1.1"
    public static let healthCheckURL = "https://\(healthCheckHost)/cdn-cgi/trace"
    public static func validatedAddresses(_ addresses: [String]) throws -> [String] {
        guard !addresses.isEmpty, addresses.count <= 32,
              addresses.allSatisfy({ address in
                  guard !address.contains("\0") else { return false }
                  var v4 = in_addr(); var v6 = in6_addr()
                  return address.withCString { inet_pton(AF_INET, $0, &v4) == 1 || inet_pton(AF_INET6, $0, &v6) == 1 }
              }) else { throw VPNError.invalidConfiguration }
        return addresses
    }

    public static func networkSettings(remoteAddress: String) throws -> NEPacketTunnelNetworkSettings {
        _ = try validatedAddresses([remoteAddress])
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: remoteAddress)
        settings.mtu = 1_400
        let ipv4 = NEIPv4Settings(addresses: ["198.18.0.1"], subnetMasks: ["255.255.255.0"])
        ipv4.includedRoutes = [NEIPv4Route.default()]
        settings.ipv4Settings = ipv4
        let ipv6 = NEIPv6Settings(addresses: ["fd74:7662:6500::1"], networkPrefixLengths: [64])
        ipv6.includedRoutes = [NEIPv6Route.default()]
        settings.ipv6Settings = ipv6
        // AAAA queries work over IPv4. An unreachable IPv6 resolver can stall otherwise healthy lookups.
        // shortcut: these resolvers require IPv4 egress; add per-node resolvers for IPv6-only exits.
        let dns = NEDNSSettings(servers: ["1.1.1.1", "1.0.0.1"])
        dns.matchDomains = [""]
        dns.matchDomainsNoSearch = true
        settings.dnsSettings = dns
        return settings
    }

    public static func build(node: VPNNode, descriptor: Int32, addresses: [String],
                             routing: VPNRoutingRules = VPNRoutingRules(), trafficLog: String? = nil,
                             probe: VPNTunnelProbe? = nil) throws -> Data {
        guard descriptor >= 0 else { throw VPNError.invalidConfiguration }
        _ = try validatedAddresses(addresses)
        var outbound = try node.validatedOutbound()
        outbound["tag"] = "proxy"
        var stream = outbound["streamSettings"] as? [String: Any] ?? [:]
        var sockopt = stream["sockopt"] as? [String: Any] ?? [:]
        sockopt["domainStrategy"] = "UseIP"
        stream["sockopt"] = sockopt
        outbound["streamSettings"] = stream
        guard trafficLog == nil || !routing.isFullTunnel else { throw VPNError.invalidConfiguration }
        var inbound: [String: Any] = ["tag": "vibe-tun", "protocol": "tun", "port": 0,
                                      "settings": ["name": "vibe", "mtu": 1_400]]
        var outbounds = [outbound]
        var rules: [[String: Any]] = [["type": "field", "inboundTag": ["vibe-tun"], "outboundTag": "proxy"]]
        // Without exceptions the configuration stays proxy-only: no direct outbound exists at all.
        if !routing.isFullTunnel {
            // Read the site name from TLS/HTTP/QUIC so domain rules work for every app; connect to the original IP.
            inbound["sniffing"] = ["enabled": true, "destOverride": ["http", "tls", "quic"], "routeOnly": true]
            outbounds.append(["tag": "direct", "protocol": "freedom", "settings": ["domainStrategy": "AsIs"]])
            // The tunnel's resolvers always go through the proxy, so lookups are not exposed or tampered with.
            rules = [["type": "field", "inboundTag": ["vibe-tun"], "ip": ["1.1.1.1", "1.0.0.1"], "port": "53", "outboundTag": "proxy"]]
                + [["type": "field", "inboundTag": ["vibe-tun"], "ip": [healthCheckHost], "outboundTag": "proxy"]]
                + routing.xrayRules(inbound: "vibe-tun", proxy: "proxy", direct: "direct")
                + [["type": "field", "inboundTag": ["vibe-tun"], "outboundTag": routing.defaultRoute == .vpn ? "proxy" : "direct"]]
        }
        if let probe {
            // The provider's own end-to-end check always goes through the proxy, in every routing mode.
            rules.insert(["type": "field", "inboundTag": ["vibe-probe"], "outboundTag": "proxy"], at: 0)
        }
        let config: [String: Any] = [
            "env": ["xray.tun.fd": String(descriptor)],
            // The info log carries sniffed site names; it only goes to the provider's in-memory reader (a FIFO).
            "log": trafficLog.map { ["loglevel": "info", "error": $0, "access": "none", "dnsLog": false] } ?? ["loglevel": "none"],
            "dns": ["hosts": [node.host: addresses], "servers": []],
            "inbounds": [inbound] + (probe.map { [$0.inbound] } ?? []),
            "outbounds": outbounds,
            "routing": ["domainStrategy": "AsIs", "rules": rules],
        ]
        return try JSONSerialization.data(withJSONObject: config, options: [.sortedKeys])
    }
}
