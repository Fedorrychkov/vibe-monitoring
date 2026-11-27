import XCTest
@testable import VibeMonitoringCore

final class VPNRoutingReviewTests: XCTestCase {
    func testDirectEgressClosesImmediatelyWhenBoundInterfaceDisappearsOrIsReused() throws {
        final class Index: @unchecked Sendable { var value: UInt32 = 7 }
        let index = Index()
        let runtime = NetworkLockRuntime(lease: 1_000, clock: { 0 }, interfaceIndex: { _ in index.value })
        let node = String(repeating: "a", count: 64)
        runtime.install(try .init(mode: .protected, nodeID: node, directEgress: true), active: true)
        for next: UInt32 in [0, 8] {
            index.value = 7
            XCTAssertTrue(runtime.bind(try .init(nodeID: node, interface: "utun7", interfaceIndex: 7)))
            let permits = { Data().withUnsafeBytes { runtime.allows(interface: "en0", interfaceIndex: 4,
                outbound: true, packet: $0, linkLayer: .ip) } }
            XCTAssertTrue(permits())
            index.value = next
            XCTAssertFalse(permits(), "No utun packet, expired lease, or UI poll is needed to close physical egress")
        }
    }

    func testRoutingAcknowledgementRequiresExactRunningConfiguration() throws {
        let update = VPNRoutingUpdate(rules: .init(defaultRoute: .direct), observeTraffic: false)
        var health = VPNProviderHealth(nodeID: "a", running: true, reasserting: false, issue: nil)
        XCTAssertFalse(health.confirmsRouting(update), "Older components do not acknowledge routing")
        health.routingFingerprint = update.fingerprint
        XCTAssertTrue(health.confirmsRouting(update))
        XCTAssertFalse(health.confirmsRouting(.init(rules: .init(), observeTraffic: false)))
        XCTAssertEqual(try VPNRoutingUpdate.decode(update.encoded()).fingerprint, update.fingerprint)
        var stopped = VPNProviderHealth(nodeID: "a", running: false, reasserting: true, issue: "core-restarting")
        stopped.routingFingerprint = update.fingerprint
        XCTAssertFalse(stopped.confirmsRouting(update))
    }

    func testHealthProbeCannotFollowAnExplicitDirectRule() throws {
        let host = VPNTunnelConfiguration.healthCheckHost
        let rules = VPNRoutingRules(defaultRoute: .direct, entries: [.init(kind: .network, value: host + "/32", route: .direct)])
        XCTAssertEqual(rules.decision(for: host).route, .vpn)
        let node = try VPNNode(outbound: ["protocol": "trojan", "settings": ["servers": [["address": "vpn.example", "port": 443, "password": "fictional"]]],
            "streamSettings": ["security": "tls"]], index: 0)
        let data = try VPNTunnelConfiguration.build(node: node, descriptor: 7, addresses: ["192.0.2.1"], routing: rules)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let list = try XCTUnwrap((json["routing"] as? [String: Any])?["rules"] as? [[String: Any]])
        XCTAssertEqual(list[1]["ip"] as? [String], [host])
        XCTAssertEqual(list[1]["outboundTag"] as? String, "proxy")
    }

    func testLastRelatedDomainIsNotDroppedAtTheSupportedLimit() throws {
        let related = (0..<VPNRoutingRules.maximumDomainsPerEntry).map { "site\($0).example" }
        let rules = VPNRoutingRules(entries: [.init(kind: .site, value: "main.example", related: related, route: .direct)])
        let decoded = try VPNRoutingRules.decode(rules.encoded())
        let domains = decoded.xrayRules(inbound: "in", proxy: "proxy", direct: "direct").flatMap { $0["domain"] as? [String] ?? [] }
        XCTAssertEqual(domains.count, related.count + 1)
        XCTAssertTrue(domains.contains("domain:" + related.last!))
        XCTAssertThrowsError(try VPNRoutingDomain.normalize(String(repeating: "ю", count: 10_000) + ".example"))
        XCTAssertEqual(try VPNRoutingDomain.normalize("bu\u{0308}cher.example"),
                       try VPNRoutingDomain.normalize("bücher.example"))
    }
}
