import Foundation
import XCTest
@testable import VibeMonitoringCore

final class VPNRouteGroupTests: XCTestCase {
    typealias Object = [String: Any]
    private let source = "https://vpn.example/vpn/sub/" + String(repeating: "a", count: 43)

    private func outbound(_ i: Int, flat: Bool = false) -> Object {
        let id = String(format: "11111111-1111-4111-8111-%012d", i)
        let endpoint: Object = ["address": "shared.example", "port": 443]
        var settings = endpoint
        if flat {
            settings["id"] = id
        } else {
            settings["users"] = [["id": id]]
            settings = ["vnext": [settings]]
        }
        return ["protocol": "vless", "tag": flat ? "Same display name" : "proxy-\(i)", "settings": settings,
                "streamSettings": ["network": flat ? "raw" : "tcp", "security": "tls"]]
    }

    private func profile(_ members: [Int], group: String? = nil) -> Object {
        var routing = Object()
        if group != nil {
            routing["balancers"] = [["tag": "auto", "selector": ["proxy-"], "strategy": ["type": "leastPing"]]]
            routing["rules"] = [["balancerTag": "auto"]]
        }
        return ["remarks": group ?? "Same display name", "routing": routing,
                "outbounds": members.map { outbound($0) } + [["tag": "direct", "protocol": "freedom"]]]
    }

    private var profiles: [Object] {
        [profile([3,4], group: "🛡️ Auto"), profile([1,2], group: "🚀 Авто")] + (1...6).map { profile([$0]) }
    }

    private func subscription(_ data: [Object]? = nil, selected: String? = nil) throws -> VPNSubscription {
        let nodes = try VPNNode.parse(outbounds: [6,1,2,3,4,5].map { outbound($0, flat: true) })
        let json = try JSONSerialization.data(withJSONObject: data ?? profiles)
        return try VPNSubscription(sourceURL: source, nodes: nodes, selectedID: selected, groups: VPNRouteGroups(profiles: json, nodes: nodes))
    }

    func testSameOriginCompanionOnlyForSupportedFullLinks() throws {
        for suffix in ["", "?format=xray", "?format=vless"] {
            let feeds = try XCTUnwrap(VPNRouteGroups.feeds(for: URL(string: source + suffix)!))
            XCTAssertEqual(feeds.links.absoluteString, source + "?format=vless")
            XCTAssertEqual(feeds.profiles.absoluteString, source + "?format=xray")
        }
        for suffix in ["?format=vless&routing=ru-direct", "?format=xray&format=vless", "?token=other", "?format=sing-box", "/extra", "#a"] {
            XCTAssertNil(VPNRouteGroups.feeds(for: URL(string: source + suffix)!))
        }
        XCTAssertNil(VPNRouteGroups.feeds(for: URL(string: "https://vpn.example/feed")!))
    }

    func testGroupsMatchAuthenticatedRoutesDespiteIdenticalHostNameAndPort() throws {
        var sub = try subscription()
        let n = sub.nodes
        XCTAssertEqual(sub.selectedID, n[1].id)
        XCTAssertEqual(sub.failoverCandidates, [n[2].id])
        sub.selectedID = n[4].id
        XCTAssertEqual(sub.failoverCandidates, [n[3].id])
        sub.selectedID = n[0].id
        XCTAssertTrue(sub.failoverCandidates.isEmpty)
        XCTAssertNil(try subscription(selected: "removed").selectedID)
    }

    func testFastManualOrRestrictedTCPProbeNeverWinsEvenForSuggestions() throws {
        var sub = try subscription()
        let now = Date()
        let events = sub.nodes.enumerated().map { index, node in
            VPNHealthEvent(time: now.addingTimeInterval(-120), kind: .checkPassed, nodeID: node.id,
                           milliseconds: index == 2 ? 500 : 1, detail: "TCP")
        } + [90,60,30].map { VPNHealthEvent(time: now.addingTimeInterval(-Double($0)), kind: .checkFailed, nodeID: sub.selectedID) }
        let history = VPNHealthHistory(events: events)
        let stability = VPNStability.assess(history, nodeID: sub.selectedID, now: now)
        func decide(_ auto: Bool) -> VPNFailoverAction {
            VPNFailoverPolicy(autoSwitch: auto).decide(stability: stability, history: history,
                                                        candidates: sub.failoverCandidates, now: now)
        }
        XCTAssertEqual(decide(true), .switchTo(nodeID: sub.nodes[2].id, reason: stability.summary))
        XCTAssertEqual(decide(false), .suggest(nodeID: sub.nodes[2].id, reason: stability.summary))
        sub.setTCPOnly(true, for: sub.nodes[2].id)
        guard case .warn = decide(true), case .warn = decide(false) else { return XCTFail("No cross-group fallback") }
    }

    func testLegacyAndMissingMetadataFailClosed() throws {
        let sub = try subscription()
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(sub)) as? Object)
        json.removeValue(forKey: "groups")
        json.removeValue(forKey: "tcpOnlyIDs")
        let legacy = try JSONDecoder().decode(VPNSubscription.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(legacy.selectedID, sub.selectedID)
        XCTAssertTrue(legacy.failoverCandidates.isEmpty)
        let manual = try subscription([profile([1])])
        XCTAssertNil(manual.selectedID)
        XCTAssertNil(manual.groups)
        XCTAssertNil(try subscription([profile([1], group: "unknown")] + profiles).groups)
        XCTAssertNil(VPNRouteGroups(profiles: Data("invalid".utf8), nodes: sub.nodes))
    }

    func testUnsupportedBalancerAndOversizedFeedHaveNoBackups() throws {
        var malformed = profiles
        var unsupported = profile([1,2], group: "🚀 Auto")
        unsupported["routing"] = ["balancers": [["selector": ["proxy-"], "tag": "auto", "strategy": ["type": "random"]]],
                                  "rules": [["balancerTag": "auto"]]]
        malformed[1] = unsupported
        XCTAssertNil(try subscription(malformed).groups)
        XCTAssertNil(VPNRouteGroups(profiles: Data(repeating: 0, count: 4 * 1024 * 1024 + 1), nodes: try subscription().nodes))
    }

    func testAmbiguousOrUnmatchedRoutesStayManual() throws {
        let duplicate = try subscription(profiles + [profile([2])])
        XCTAssertTrue(duplicate.failoverCandidates.isEmpty)
        let missing = try subscription(Array(profiles.prefix(3)))
        XCTAssertTrue(missing.failoverCandidates.isEmpty)
        var overlap = profiles
        overlap[0] = profile([2,3,4], group: "🛡 Auto")
        XCTAssertTrue(try subscription(overlap).failoverCandidates.isEmpty)
    }

    func testTCPOnlyOverridesPersistAndCannotPromotePersonalRoutes() throws {
        var sub = try subscription()
        let id = sub.nodes[1].id
        sub.setTCPOnly(true, for: id)
        sub = try JSONDecoder().decode(VPNSubscription.self, from: JSONEncoder().encode(sub))
        XCTAssertTrue(sub.isTCPOnly(id))
        XCTAssertTrue(sub.failoverCandidates.isEmpty)
        let refreshed = try VPNSubscription(sourceURL: source, nodes: sub.nodes, groups: sub.groups, tcpOnlyIDs: sub.tcpOnlyIDs ?? [])
        XCTAssertNotEqual(refreshed.selectedID, id)
        XCTAssertTrue(refreshed.isTCPOnly(id))
        sub.setTCPOnly(false, for: id)
        XCTAssertEqual(sub.failoverCandidates.count, 1)
        let personal = sub.nodes[0].id
        sub.setTCPOnly(true, for: personal)
        sub.setTCPOnly(false, for: personal)
        XCTAssertNil(sub.automaticGroup(for: personal))
    }
}
