import Foundation
import VibeXray
import VibeMonitoringCore

// Only fictional nodes are used. No runXray, live network probe or TUN is started.
do {
    let uuid = "11111111-1111-4111-8111-111111111111"
    let key = Data([9] + Array(repeating: UInt8(0), count: 31)).base64EncodedString().replacingOccurrences(of: "=", with: "")
    let download: [String: Any] = ["address": "vpn.example", "port": 443, "network": "xhttp", "security": "tls",
                                    "tlsSettings": ["serverName": "vpn.example"], "xhttpSettings": ["path": "/down"]]
    let extraData = try JSONSerialization.data(withJSONObject: ["downloadSettings": download])
    let extra = String(data: extraData, encoding: .utf8)!.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
    let samples = [
        "vless://\(uuid)@vpn.example:443?type=tcp&security=tls&sni=vpn.example#TLS",
        "vless://\(uuid)@vpn.example:443?type=tcp&security=reality&sni=vpn.example&pbk=\(key)&fp=chrome&sid=abcd#Reality",
        "vmess://\(uuid)@vpn.example:443?encryption=auto&type=ws&security=tls&sni=vpn.example&path=%2Fw#VMess",
        "trojan://synthetic-password@vpn.example:443?type=tcp&security=tls&sni=vpn.example#Trojan",
        "vless://\(uuid)@vpn.example:443?type=xhttp&security=tls&sni=vpn.example&path=%2Fx&mode=packet-up#XHTTP",
        "vless://\(uuid)@vpn.example:443?type=xhttp&security=tls&sni=vpn.example&path=%2Fx&extra=\(extra)#XHTTP-download",
    ]
    let nodes = try XrayCore.importSubscription(Data(samples.joined(separator: "\n").utf8))
    guard nodes.count == 6, Set(nodes.map(\.kind)) == ["vless", "vmess", "trojan"] else { throw VPNError.invalidSubscription }
    let downloadNode = nodes.first { $0.name == "XHTTP-download" }!
    let downloadStream = try downloadNode.validatedOutbound()["streamSettings"] as! [String: Any]
    let downloadSettings = downloadStream["xhttpSettings"] as! [String: Any]
    guard (downloadSettings["extra"] as? [String: Any])?["downloadSettings"] is [String: Any] else { throw VPNError.invalidSubscription }
    for node in nodes {
      for routing in [VPNRoutingRules(), VPNRoutingRules(defaultRoute: .direct),
                      VPNRoutingRules(entries: [.init(kind: .site, value: "direct.example", route: .direct)])] {
        let generated = try VPNTunnelConfiguration.build(node: node, descriptor: 7, addresses: ["192.0.2.10"], routing: routing)
        var config = try JSONSerialization.jsonObject(with: generated) as! [String: Any]
        // Constructor validation excludes TUN/env: upstream testXray is not a sandbox.
        config.removeValue(forKey: "inbounds")
        config.removeValue(forKey: "env")
        let safeFixture = String(data: try JSONSerialization.data(withJSONObject: config), encoding: .utf8)!
        _ = try XrayCore.invoke("testXray", payload: ["xrayJson": safeFixture])
      }
    }
    guard try XrayCore.invoke("getXrayState")["running"] as? Bool == false else { throw VPNError.invalidConfiguration }
    print("Pinned core: VLESS/TLS, Reality, VMessAEAD, Trojan and XHTTP fixtures and three routing modes passed. No tunnel was started.")
} catch {
    fputs("VPN engine validation failed; no tunnel was started.\n", stderr)
    exit(1)
}
