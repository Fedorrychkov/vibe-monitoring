import XCTest
@testable import VibeMonitoringCore

final class VPNTunnelHealthTests: XCTestCase {
    private let node = "a".padding(toLength: 64, withPad: "a", startingAt: 0)

    func testProbeAcceptsOnlyRepliesFromTheTarget() {
        XCTAssertTrue(VPNTunnelProbe.passed(Data("HTTP/1.1 200 OK\r\nServer: cloudflare\r\nContent-Type: text/plain\r\n\r\nfl=1".utf8)))
        XCTAssertTrue(VPNTunnelProbe.passed(Data("HTTP/1.1 301 Moved Permanently\r\nserver: Cloudflare\r\n\r\n".utf8)))
        // The core's own answers when the server cannot be reached or credentials are wrong.
        XCTAssertFalse(VPNTunnelProbe.passed(Data("HTTP/1.1 503 Service Unavailable\r\nConnection: close\r\n\r\n".utf8)))
        XCTAssertFalse(VPNTunnelProbe.passed(Data("HTTP/1.1 407 Proxy Authentication Required\r\nServer: cloudflare\r\n\r\n".utf8)))
        XCTAssertFalse(VPNTunnelProbe.passed(Data("HTTP/1.1 200 OK\r\nServer: nginx\r\n\r\n".utf8)))
        XCTAssertFalse(VPNTunnelProbe.passed(Data()))
        XCTAssertFalse(VPNTunnelProbe.passed(Data("garbage".utf8)))
    }

    func testProbeRequestCarriesCredentialsAndStaysOnLoopback() throws {
        let probe = try VPNTunnelProbe(port: 40_000)
        let text = String(decoding: probe.request, as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("GET http://1.1.1.1/cdn-cgi/trace HTTP/1.1\r\n"))
        XCTAssertTrue(text.contains("Proxy-Authorization: Basic " + Data("\(probe.user):\(probe.password)".utf8).base64EncodedString()))
        XCTAssertEqual(probe.inbound["listen"] as? String, "127.0.0.1")
        XCTAssertThrowsError(try VPNTunnelProbe(port: 80))
        XCTAssertThrowsError(try VPNTunnelProbe(port: 40_000, user: "short", password: VPNTunnelProbe.token()))
    }

    func testConfigRoutesProbeThroughProxyInEveryMode() throws {
        let probe = try VPNTunnelProbe(port: 40_001)
        var split = VPNRoutingRules(defaultRoute: .direct)
        try split.upsert(VPNRoutingEntry.parse("example.com", route: .vpn))
        for rules in [VPNRoutingRules(), split] {
            let data = try VPNTunnelConfiguration.build(node: VPNTestNode.make(), descriptor: 9, addresses: ["192.0.2.10"],
                                                        routing: rules, probe: probe)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let inbounds = try XCTUnwrap(json["inbounds"] as? [[String: Any]])
            XCTAssertEqual(inbounds.map { $0["tag"] as? String }, ["vibe-tun", "vibe-probe"])
            let first = try XCTUnwrap(((json["routing"] as? [String: Any])?["rules"] as? [[String: Any]])?.first)
            XCTAssertEqual(first["inboundTag"] as? [String], ["vibe-probe"])
            XCTAssertEqual(first["outboundTag"] as? String, "proxy")
        }
    }

    func testRecoveryRetriesThenRestartsThenAsksForReconnect() {
        var recovery = VPNTunnelRecovery()
        XCTAssertEqual(recovery.record(passed: false, networkAvailable: true), .retrySoon)
        XCTAssertEqual(recovery.record(passed: false, networkAvailable: true), .restartCore)
        XCTAssertEqual(recovery.record(passed: false, networkAvailable: true), .retrySoon)
        XCTAssertEqual(recovery.record(passed: false, networkAvailable: true), .restartCore)
        XCTAssertEqual(recovery.record(passed: false, networkAvailable: true), .retrySoon)
        XCTAssertEqual(recovery.record(passed: false, networkAvailable: true), .requestReconnect)
        XCTAssertTrue(recovery.needsReconnect)
        XCTAssertEqual(recovery.record(passed: false, networkAvailable: true), .requestReconnect)
        XCTAssertEqual(recovery.nextProbeDelay, 5)
        XCTAssertEqual(recovery.record(passed: true, networkAvailable: true), .none)
        XCTAssertFalse(recovery.needsReconnect)
        XCTAssertEqual(recovery.restartsSincePass, 0)
        XCTAssertEqual(recovery.nextProbeDelay, 20)
    }

    func testRecoveryNeverBlamesTheTunnelWithoutNetwork() {
        var recovery = VPNTunnelRecovery()
        for _ in 0..<10 { XCTAssertEqual(recovery.record(passed: false, networkAvailable: false), .none) }
        XCTAssertEqual(recovery.restartsSincePass, 0)
        XCTAssertEqual(recovery.record(passed: false, networkAvailable: true), .retrySoon)
    }

    func testReconnectPolicyHasCooldownAndLimit() {
        let now = Date()
        var history = VPNHealthHistory()
        XCTAssertTrue(VPNReconnectPolicy().allows(history: history, nodeID: node, now: now))
        history.append(.init(time: now.addingTimeInterval(-30), kind: .reconnect, nodeID: node), now: now)
        XCTAssertFalse(VPNReconnectPolicy().allows(history: history, nodeID: node, now: now))
        XCTAssertTrue(VPNReconnectPolicy().allows(history: history, nodeID: "other", now: now))
        history = VPNHealthHistory(events: (1...3).map { .init(time: now.addingTimeInterval(Double(-$0) * 300), kind: .reconnect, nodeID: node) })
        XCTAssertFalse(VPNReconnectPolicy().allows(history: history, nodeID: node, now: now))
        XCTAssertTrue(VPNReconnectPolicy().allows(history: history, nodeID: node, now: now.addingTimeInterval(3_600)))
    }
}

enum VPNTestNode {
    static func make() throws -> VPNNode {
        try VPNNode(outbound: [
            "protocol": "vless",
            "settings": ["vnext": [["address": "vpn.example", "port": 443, "users": [["id": UUID().uuidString, "encryption": "none"]]]]],
            "streamSettings": ["network": "tcp", "security": "reality",
                               "realitySettings": ["serverName": "www.example.com", "publicKey": "key", "fingerprint": "chrome"]],
        ], index: 0)
    }
}
