import XCTest
@testable import VibeMonitoringCore

final class VPNTunnelHealthTests: XCTestCase {
    private let node = "a".padding(toLength: 64, withPad: "a", startingAt: 0)

    func testProbeCountsOnlyAnsweredHTTPSRequests() {
        XCTAssertTrue(VPNTunnelProbe.passed(statusCode: 200))
        XCTAssertTrue(VPNTunnelProbe.passed(statusCode: 301))
        XCTAssertTrue(VPNTunnelProbe.passed(statusCode: 404))
        XCTAssertFalse(VPNTunnelProbe.passed(statusCode: nil))
        XCTAssertFalse(VPNTunnelProbe.passed(statusCode: 503))
        XCTAssertEqual(VPNTunnelProbe.url.scheme, "https")
        XCTAssertEqual(VPNTunnelProbe.url.host, VPNTunnelConfiguration.healthCheckHost)
    }

    func testProbeInboundIsLoopbackOnlyAndAuthenticated() throws {
        let probe = try VPNTunnelProbe(port: 40_000)
        XCTAssertEqual(probe.inbound["listen"] as? String, "127.0.0.1")
        let accounts = (probe.inbound["settings"] as? [String: Any])?["accounts"] as? [[String: String]]
        XCTAssertEqual(accounts?.first?["user"], probe.user)
        XCTAssertNotEqual(probe.user, try VPNTunnelProbe(port: 40_000).user)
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

    func testLighterStepsDoNotUseUpReconnects() {
        let now = Date()
        let history = VPNHealthHistory(events: [
            .init(time: now.addingTimeInterval(-10), kind: .reconnect, nodeID: node, detail: "lock-rebind"),
            .init(time: now.addingTimeInterval(-5), kind: .reconnect, nodeID: node, detail: "server-address-changed"),
        ])
        XCTAssertTrue(VPNReconnectPolicy().allows(history: history, nodeID: node, now: now))
    }

    func testRecoveryRecordsOneEventPerAttemptAndAddressUpdatesKeepTheBudget() {
        let now = Date()
        var history = VPNHealthHistory()
        // Four automatic attempts that each found a new server address: no full reconnect happened.
        for minute in 0..<4 {
            let at = now.addingTimeInterval(Double(minute - 4) * 60)
            history.append(VPNReconnectPolicy.event(reason: "no-traffic", nodeID: node, addressChanged: true, time: at), now: now)
        }
        XCTAssertEqual(history.events.count, 4)
        XCTAssertTrue(VPNReconnectPolicy().allows(history: history, nodeID: node, now: now))
        // Real reconnects still hit the limit.
        for minute in 0..<3 {
            let at = now.addingTimeInterval(Double(minute - 10) * 120)
            history.append(VPNReconnectPolicy.event(reason: "no-traffic", nodeID: node, addressChanged: false, time: at), now: now)
        }
        XCTAssertFalse(VPNReconnectPolicy().allows(history: history, nodeID: node, now: now))
    }

    func testAddressRefreshFinishesBeforeTheAppStopsWaiting() {
        // Two resolvers, A and AAAA in parallel per resolver: worst case two request timeouts.
        XCTAssertLessThanOrEqual(2 * VPNServerAddressRefresh.requestTimeout, VPNServerAddressRefresh.deadline)
        XCTAssertLessThan(VPNServerAddressRefresh.deadline, VPNServerAddressRefresh.replyTimeout)
    }

    func testLockRecoveryWaitsThenRebindsThenReconnects() {
        let start = Date()
        XCTAssertEqual(VPNLockRecovery.step(unconfirmedSince: nil, lastRebind: nil, now: start), .wait)
        XCTAssertEqual(VPNLockRecovery.step(unconfirmedSince: start, lastRebind: nil, now: start.addingTimeInterval(5)), .wait)
        let rebindAt = start.addingTimeInterval(15)
        XCTAssertEqual(VPNLockRecovery.step(unconfirmedSince: start, lastRebind: nil, now: rebindAt), .rebind)
        XCTAssertEqual(VPNLockRecovery.step(unconfirmedSince: start, lastRebind: rebindAt, now: rebindAt.addingTimeInterval(5)), .wait)
        XCTAssertEqual(VPNLockRecovery.step(unconfirmedSince: start, lastRebind: rebindAt, now: rebindAt.addingTimeInterval(15)), .reconnect)
        // Long after the last rebind a fresh episode starts with a rebind again.
        XCTAssertEqual(VPNLockRecovery.step(unconfirmedSince: start, lastRebind: rebindAt, now: rebindAt.addingTimeInterval(200)), .rebind)
    }

    func testServerAddressRefreshParsesDoHAndReplacesOnlyOnChange() {
        let reply = Data(#"{"Status":0,"Answer":[{"name":"vpn.example","type":5,"data":"cdn.example."},{"type":1,"data":"203.0.113.7"},{"type":28,"data":"2001:db8::7"},{"type":1,"data":"not-an-ip"}]}"#.utf8)
        XCTAssertEqual(VPNServerAddressRefresh.parse(reply), ["203.0.113.7", "2001:db8::7"])
        XCTAssertNil(VPNServerAddressRefresh.parse(Data(#"{"Status":3}"#.utf8)))
        XCTAssertNil(VPNServerAddressRefresh.parse(Data("<html>".utf8)))
        XCTAssertEqual(VPNServerAddressRefresh.parse(Data(#"{"Status":0}"#.utf8)), [])
        XCTAssertTrue(VPNServerAddressRefresh.shouldReplace(saved: ["192.0.2.10"], fresh: ["203.0.113.7"]))
        XCTAssertFalse(VPNServerAddressRefresh.shouldReplace(saved: ["192.0.2.10", "2001:db8::1"], fresh: ["2001:db8::1", "192.0.2.10"]))
        // Round-robin pool: a still-published cached address means the cache is not stale.
        XCTAssertFalse(VPNServerAddressRefresh.shouldReplace(saved: ["192.0.2.10", "192.0.2.11"], fresh: ["192.0.2.11", "192.0.2.12"]))
        let now = Date()
        let updated = VPNHealthHistory(events: [VPNReconnectPolicy.event(reason: "no-traffic", nodeID: node, addressChanged: true,
                                                                         time: now.addingTimeInterval(-60))])
        XCTAssertFalse(VPNServerAddressRefresh.allowed(history: updated, nodeID: node, now: now))
        XCTAssertTrue(VPNServerAddressRefresh.allowed(history: updated, nodeID: node, now: now.addingTimeInterval(300)))
        XCTAssertFalse(VPNServerAddressRefresh.shouldReplace(saved: ["192.0.2.10"], fresh: nil))
        XCTAssertFalse(VPNServerAddressRefresh.shouldReplace(saved: ["192.0.2.10"], fresh: []))
        XCTAssertFalse(VPNServerAddressRefresh.shouldReplace(saved: ["192.0.2.10"], fresh: ["bogus"]))
        XCTAssertTrue(VPNServerAddressRefresh.validHost("vpn-1.example.com"))
        XCTAssertFalse(VPNServerAddressRefresh.validHost("bad..host"))
        XCTAssertFalse(VPNServerAddressRefresh.validHost("evil.example/path"))
    }

    func testResolveCommandIsExclusive() throws {
        let command = try XCTUnwrap(VPNProviderCommand.decode(try VPNProviderCommand.resolve.encoded()))
        XCTAssertEqual(command.resolveServer, true)
        XCTAssertNil(VPNProviderCommand.decode(Data(#"{"resolveServer":true,"trafficAfter":1}"#.utf8)))
        XCTAssertNil(VPNProviderCommand.decode(Data(#"{"resolveServer":false}"#.utf8)))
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
