import Foundation
import XCTest
import Security
import Darwin
import NetworkExtension
@testable import VibeMonitoringCore

final class VPNTests: XCTestCase {
    func outbound(name: String = "Demo server") -> [String: Any] {
        ["tag": name, "protocol": "vless",
         "settings": ["vnext": [["address": "vpn.example", "port": 443,
                                  "users": [["id": "11111111-1111-4111-8111-111111111111", "encryption": "none"]]]]],
         "streamSettings": ["network": "tcp", "security": "tls", "tlsSettings": ["serverName": "vpn.example"]]]
    }

    func testStableNodeIdentityAndDeduplicationDoNotDependOnDisplayName() throws {
        let first = try VPNNode(outbound: outbound(), index: 0)
        let renamed = try VPNNode(outbound: outbound(name: "Renamed"), index: 9)
        XCTAssertEqual(first.id, renamed.id)
        XCTAssertEqual(renamed.name, "Renamed")
        XCTAssertEqual(try VPNNode.parse(outbounds: [outbound(), outbound(name: "Renamed")]).count, 1)
        XCTAssertEqual(try first.validatedOutbound()["protocol"] as? String, "vless")
    }

    func testUnsafeAndUnsupportedNodesAreRejected() throws {
        var insecure = outbound()
        insecure["streamSettings"] = ["network": "tcp", "security": "none"]
        XCTAssertThrowsError(try VPNNode(outbound: insecure, index: 0))
        insecure["streamSettings"] = ["security": "tls", "tlsSettings": ["allowInsecure": true]]
        XCTAssertThrowsError(try VPNNode(outbound: insecure, index: 0))
        insecure["streamSettings"] = ["security": "tls", "tlsSettings": ["certificates": [["keyFile": "/private/not-read"]]]]
        XCTAssertThrowsError(try VPNNode(outbound: insecure, index: 0))
        var direct = outbound(); direct["protocol"] = "freedom"
        XCTAssertThrowsError(try VPNNode(outbound: direct, index: 0))
        XCTAssertEqual(try VPNNode.parse(outbounds: [direct, outbound()]).count, 1)
        XCTAssertThrowsError(try VPNNode.parse(outbounds: [direct]))
    }

    func xhttp(_ settings: [String: Any] = ["path": "/x", "mode": "auto"], tls: [String: Any] = ["serverName": "vpn.example"]) -> [String: Any] {
        var value = outbound()
        value["streamSettings"] = ["network": "xhttp", "security": "tls", "tlsSettings": tls, "xhttpSettings": settings]
        return value
    }

    func testXHTTPIsAcceptedOnlyWhenEveryConnectionGoesToTheNodeOverTCP() throws {
        XCTAssertEqual(try VPNNode(outbound: xhttp(), index: 0).kind, "vless")
        let sameServer: [String: Any] = ["address": "VPN.example", "port": 443, "network": "xhttp", "security": "tls",
                                         "tlsSettings": ["serverName": "vpn.example"]]
        XCTAssertNoThrow(try VPNNode(outbound: xhttp(["path": "/x", "extra": ["xmux": ["maxConcurrency": "16-32"],
                                                                               "downloadSettings": sameServer]]), index: 0))
        var elsewhere = sameServer; elsewhere["address"] = "download.example"
        XCTAssertThrowsError(try VPNNode(outbound: xhttp(["extra": ["downloadSettings": elsewhere]]), index: 0),
                             "a download path to another host would bypass the network lock")
        var otherPort = sameServer; otherPort["port"] = 8443
        XCTAssertThrowsError(try VPNNode(outbound: xhttp(["extra": ["downloadSettings": otherPort]]), index: 0))
        var plain = sameServer; plain["security"] = "none"
        XCTAssertThrowsError(try VPNNode(outbound: xhttp(["extra": ["downloadSettings": plain]]), index: 0))
        var insecure = sameServer; insecure["tlsSettings"] = ["allowInsecure": true]
        XCTAssertThrowsError(try VPNNode(outbound: xhttp(["extra": ["downloadSettings": insecure]]), index: 0))
        XCTAssertThrowsError(try VPNNode(outbound: xhttp(tls: ["serverName": "vpn.example", "alpn": ["h3"]]), index: 0),
                             "HTTP/3 needs UDP to the server, which the network lock blocks")
        XCTAssertNoThrow(try VPNNode(outbound: xhttp(tls: ["serverName": "vpn.example", "alpn": ["h2", "http/1.1"]]), index: 0))
    }

    func testXHTTPDownloadValidationMatchesCorePrecedenceAndTransport() throws {
        let same: [String: Any] = ["address": "vpn.example", "port": 443, "network": "xhttp", "security": "tls"]
        XCTAssertNoThrow(try VPNNode(outbound: xhttp(["downloadSettings": same]), index: 0))
        var other = same; other["address"] = "other.example"
        XCTAssertThrowsError(try VPNNode(outbound: xhttp(["downloadSettings": other]), index: 0))
        XCTAssertNoThrow(try VPNNode(outbound: xhttp(["downloadSettings": other, "extra": [:]]), index: 0),
                         "extra replaces direct downloadSettings in the pinned core")
        for change: [String: Any] in [["network": "kcp"], ["network": "tcp"], ["method": "kcp"],
                                      ["port": 0], ["tlsSettings": ["alpn": ["h3"]]],
                                      ["finalmask": [:]], ["sockopt": ["dialerProxy": "other"]],
                                      ["xhttpSettings": ["downloadSettings": same]]] {
            let download = same.merging(change) { _, value in value }
            for settings in [["downloadSettings": download], ["extra": ["downloadSettings": download]]] {
                XCTAssertThrowsError(try VPNNode(outbound: xhttp(settings), index: 0))
            }
        }
        var noPort = same; noPort.removeValue(forKey: "port")
        XCTAssertThrowsError(try VPNNode(outbound: xhttp(["downloadSettings": noPort]), index: 0))
        var override = xhttp()
        var stream = override["streamSettings"] as! [String: Any]
        stream["method"] = "kcp"; override["streamSettings"] = stream
        XCTAssertThrowsError(try VPNNode(outbound: override, index: 0))
        stream.removeValue(forKey: "method"); stream["address"] = "other.example"; override["streamSettings"] = stream
        XCTAssertThrowsError(try VPNNode(outbound: override, index: 0))
    }

    func testCurrentCoreFlatSettingsAreAccepted() throws {
        var current = outbound()
        current["settings"] = ["address": "vpn.example", "port": 443,
                               "id": "11111111-1111-4111-8111-111111111111", "encryption": "none"]
        let node = try VPNNode(outbound: current, index: 0)
        XCTAssertEqual(node.host, "vpn.example")
        XCTAssertEqual(node.port, 443)
    }

    func testOnlyPlainOrBase64ShareLinksReachTheNativeConverter() throws {
        let uri = "vless://11111111-1111-4111-8111-111111111111@vpn.example:443?type=tcp&security=tls#Demo"
        XCTAssertEqual(try VPNSubscriptionText.normalize(Data(uri.utf8)), uri)
        XCTAssertEqual(try VPNSubscriptionText.normalize(Data(Data(uri.utf8).base64EncodedString().utf8)), uri)
        XCTAssertThrowsError(try VPNSubscriptionText.normalize(Data("{\"outbounds\":[]}".utf8)))
        XCTAssertThrowsError(try VPNSubscriptionText.normalize(Data("<html>not a subscription</html>".utf8)))
        XCTAssertThrowsError(try VPNSubscriptionText.normalize(Data(uri.replacingOccurrences(of: "type=tcp", with: "type=ws&extra=unsafe").utf8)))
        XCTAssertThrowsError(try VPNSubscriptionText.normalize(Data(uri.replacingOccurrences(of: "type=tcp", with: "type=kcp").utf8)))
        let xhttp = uri.replacingOccurrences(of: "type=tcp", with: "type=xhttp&extra=%7B%7D")
        XCTAssertEqual(try VPNSubscriptionText.normalize(Data(xhttp.utf8)), xhttp, "XHTTP settings are checked after conversion")
        XCTAssertThrowsError(try VPNSubscriptionText.normalize(Data(repeating: 65, count: 4 * 1024 * 1024 + 1)))
    }

    func testGeneratedConfigHasOnlyTheSelectedProxyAndNoDirectFallback() throws {
        let node = try VPNNode(outbound: outbound(), index: 0)
        let data = try VPNTunnelConfiguration.build(node: node, descriptor: 9, addresses: ["192.0.2.10", "2001:db8::1"])
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let outbounds = try XCTUnwrap(json["outbounds"] as? [[String: Any]])
        XCTAssertEqual(outbounds.count, 1)
        XCTAssertEqual(outbounds[0]["protocol"] as? String, "vless")
        XCTAssertEqual((json["env"] as? [String: String])?["xray.tun.fd"], "9")
        XCTAssertEqual((json["log"] as? [String: String])?["loglevel"], "none")
        XCTAssertThrowsError(try VPNTunnelConfiguration.build(node: node, descriptor: -1, addresses: ["192.0.2.10"]))
        XCTAssertThrowsError(try VPNTunnelConfiguration.build(node: node, descriptor: 9, addresses: ["not-an-address"]))
    }

    func testResolverTransportChangePreservesFullIPv4AndIPv6Capture() throws {
        let settings = try VPNTunnelConfiguration.networkSettings(remoteAddress: "192.0.2.10")
        let dns = try XCTUnwrap(settings.dnsSettings)
        XCTAssertEqual(dns.servers, ["1.1.1.1", "1.0.0.1"])
        XCTAssertEqual(dns.matchDomains, [""])
        XCTAssertTrue(dns.matchDomainsNoSearch)
        let v4 = try XCTUnwrap(settings.ipv4Settings)
        let v6 = try XCTUnwrap(settings.ipv6Settings)
        XCTAssertEqual(v4.includedRoutes?.count, 1)
        XCTAssertEqual(v4.includedRoutes?.first?.destinationAddress, "0.0.0.0")
        XCTAssertEqual(v4.includedRoutes?.first?.destinationSubnetMask, "0.0.0.0")
        XCTAssertEqual(v6.includedRoutes?.count, 1)
        XCTAssertEqual(v6.includedRoutes?.first?.destinationAddress, "::")
        XCTAssertEqual(v6.includedRoutes?.first?.destinationNetworkPrefixLength, 0)
        XCTAssertTrue(v4.excludedRoutes?.isEmpty ?? true)
        XCTAssertTrue(v6.excludedRoutes?.isEmpty ?? true)
        XCTAssertEqual(settings.mtu, 1_400)
        XCTAssertThrowsError(try VPNTunnelConfiguration.networkSettings(remoteAddress: "unresolved.example"))
    }

    func testMenuProcessCannotWriteSystemCredentialsOrProbeStorage() throws {
        guard geteuid() != 0 else { throw XCTSkip("This check must run as an ordinary user") }
        let node = try VPNNode(outbound: outbound(), index: 0)
        XCTAssertThrowsError(try VPNKeychain.saveSelected(node)) { error in
            XCTAssertEqual(error as? VPNCredentialFailure, VPNCredentialFailure(.privileges, errSecAuthFailed))
        }
        XCTAssertThrowsError(try VPNKeychain.probeSelectedStorage()) { error in
            XCTAssertEqual(error as? VPNCredentialFailure, VPNCredentialFailure(.privileges, errSecAuthFailed))
        }
    }

    func testProvisioningPayloadIsBoundedAndRevalidated() throws {
        let node = try VPNNode(outbound: outbound(), index: 0)
        let data = try JSONEncoder().encode(node)
        XCTAssertEqual(try VPNNode.decodeValidated(data), node)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json["host"] = "changed.example"
        XCTAssertThrowsError(try VPNNode.decodeValidated(JSONSerialization.data(withJSONObject: json)))
        XCTAssertThrowsError(try VPNNode.decodeValidated(Data(repeating: 65, count: 256 * 1024 + 1)))
    }

    func testXPCRequirementsBindBothPeersToTheirTeamAndExactBundleID() throws {
        for peer in [VPNCredentialIdentity.Peer.app, .provider] {
            let text = try VPNCredentialIdentity.requirement(for: peer, team: "ABCDE12345")
            XCTAssertTrue(text.contains("identifier \"\(peer.rawValue)\""))
            XCTAssertTrue(text.contains("certificate leaf[subject.OU] = \"ABCDE12345\""))
            var requirement: SecRequirement?
            XCTAssertEqual(SecRequirementCreateWithString(text as CFString, [], &requirement), errSecSuccess)
        }
        XCTAssertThrowsError(try VPNCredentialIdentity.requirement(for: .app, team: "ABCDE12345\" or true"))
    }

    func testCredentialServiceNamesChangeAcrossBuildsAndRejectMissingMetadata() throws {
        let old = try VPNCredentialIdentity.serviceName(team: "ABCDE12345", build: "8")
        let updated = try VPNCredentialIdentity.serviceName(team: "ABCDE12345", build: "9")
        XCTAssertEqual(updated, "ABCDE12345.dev.vibemonitoring.app.tunnel.9")
        XCTAssertNotEqual(old, updated)
        for build in [nil, "", "9/other", "9.other", "99999999999"] as [String?] {
            XCTAssertThrowsError(try VPNCredentialIdentity.serviceName(team: "ABCDE12345", build: build))
        }
    }

    func testUnverifiedOrStaleProviderStateNeverTurnsTheShieldGreen() {
        let health = VPNProviderHealth(nodeID: "demo", running: true, reasserting: false, issue: nil)
        XCTAssertEqual(VPNProtectionState.evaluate(requested: true, policyValid: true, system: "connected", health: health, healthAge: 1, expectedNodeID: "demo"), .connected)
        XCTAssertEqual(VPNProtectionState.evaluate(requested: true, policyValid: true, system: "connected", health: health, healthAge: 9, expectedNodeID: "demo"), .unverified)
        XCTAssertEqual(VPNProtectionState.evaluate(requested: true, policyValid: false, system: "connected", health: health, healthAge: 1, expectedNodeID: "demo"), .unverified)
        XCTAssertEqual(VPNProtectionState.evaluate(requested: true, policyValid: true, system: "disconnected", health: health, healthAge: 1, expectedNodeID: "demo"), .unverified)
        XCTAssertEqual(VPNProtectionState.evaluate(requested: true, policyValid: true, system: "connected", health: health, healthAge: 1, expectedNodeID: "other"), .unverified)
        let reconnecting = VPNProviderHealth(nodeID: "demo", running: false, reasserting: true, issue: "core-restarting")
        XCTAssertEqual(VPNProtectionState.evaluate(requested: true, policyValid: true, system: "reasserting", health: reconnecting, healthAge: 1, expectedNodeID: "demo"), .blocked)
        XCTAssertEqual(VPNProtectionState.evaluate(requested: false, policyValid: false, system: "disconnected", health: nil, healthAge: nil, expectedNodeID: nil), .off)
        let contradictory = VPNProviderHealth(nodeID: "demo", running: true, reasserting: false, issue: "core-restart-failed")
        XCTAssertEqual(VPNProtectionState.evaluate(requested: true, policyValid: true, system: "connected", health: contradictory, healthAge: 1, expectedNodeID: "demo"), .unverified)
    }
}
