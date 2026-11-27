import Foundation
import XCTest
@testable import VibeMonitoringCore

final class VPNRoutingTests: XCTestCase {
    func testPastedLinksBecomeDomains() throws {
        XCTAssertEqual(try VPNRoutingDomain.normalize("https://www.Sberbank.ru/ru/person?x=1#a"), "sberbank.ru")
        XCTAssertEqual(try VPNRoutingDomain.normalize("  api.example.com:8443/path "), "api.example.com")
        XCTAssertEqual(try VPNRoutingDomain.normalize("*.example.com"), "example.com")
        XCTAssertEqual(try VPNRoutingDomain.normalize("user:pw@host.example.org"), "host.example.org")
        XCTAssertEqual(try VPNRoutingDomain.normalize("www.co"), "www.co")
        XCTAssertEqual(try VPNRoutingDomain.normalize("госуслуги.рф"), "xn--c1aapkosapc.xn--p1ai")
        XCTAssertEqual(try VPNRoutingDomain.normalize("https://пример.испытание/"), "xn--e1afmkfd.xn--80akhbyknj4f")
        for bad in ["", "localhost.", "nodot", "a..b", "-bad.com", "bad_.com", "1.2.3", "x y.com"] where bad != "localhost." {
            XCTAssertThrowsError(try VPNRoutingDomain.normalize(bad), bad)
        }
    }

    func testNetworksAreNormalized() {
        XCTAssertEqual(VPNRoutingNetwork.normalize("10.1.2.3/8"), "10.0.0.0/8")
        XCTAssertEqual(VPNRoutingNetwork.normalize("192.168.1.10"), "192.168.1.10/32")
        XCTAssertEqual(VPNRoutingNetwork.normalize("2001:db8::1/32"), "2001:db8::/32")
        XCTAssertNil(VPNRoutingNetwork.normalize("10.0.0.0/33"))
        XCTAssertNil(VPNRoutingNetwork.normalize("example.com"))
    }

    func testMostSpecificRuleWinsIncludingRelatedDomains() throws {
        var rules = VPNRoutingRules(defaultRoute: .vpn)
        var bank = try VPNRoutingEntry.parse("https://bank.example/login", route: .direct)
        bank.related = ["bank-cdn.example", "api.bankpartner.example"]
        try rules.upsert(bank)
        try rules.upsert(try VPNRoutingEntry.parse("chat.bank.example", route: .vpn))
        try rules.upsert(try VPNRoutingEntry.parse("192.168.0.0/16", route: .direct))
        XCTAssertEqual(rules.decision(for: "www.bank.example").route, .direct)
        XCTAssertEqual(rules.decision(for: "static.bank-cdn.example").matched, "bank-cdn.example")
        XCTAssertEqual(rules.decision(for: "api.bankpartner.example").route, .direct)
        XCTAssertEqual(rules.decision(for: "bankpartner.example").route, .vpn)
        XCTAssertEqual(rules.decision(for: "chat.bank.example").route, .vpn)
        XCTAssertEqual(rules.decision(for: "notbank.example").route, .vpn)
        XCTAssertEqual(rules.decision(for: "192.168.4.2").route, .direct)
        XCTAssertFalse(rules.isFullTunnel)

        rules.entries[0].enabled = false
        rules.entries[2].enabled = false
        XCTAssertTrue(rules.isFullTunnel)
    }

    func testUpsertMergesRelatedDomains() throws {
        var rules = VPNRoutingRules()
        try rules.upsert(VPNRoutingEntry(kind: .site, value: "a.example", related: ["cdn.example"], route: .direct))
        try rules.upsert(VPNRoutingEntry(kind: .site, value: "a.example", related: ["api.example"], route: .vpn))
        XCTAssertEqual(rules.entries.count, 1)
        XCTAssertEqual(rules.entries[0].related, ["cdn.example", "api.example"])
        XCTAssertEqual(rules.entries[0].route, .vpn)
    }

    func testDecodeRejectsTamperedRules() throws {
        let good = VPNRoutingRules(entries: [VPNRoutingEntry(kind: .site, value: "a.example", route: .direct)])
        XCTAssertEqual(try VPNRoutingRules.decode(good.encoded()), good)
        for bad in [VPNRoutingEntry(kind: .site, value: "A.example", route: .direct),
                    VPNRoutingEntry(kind: .site, value: "a.example", related: ["bad domain"], route: .direct),
                    VPNRoutingEntry(kind: .network, value: "10.1.0.0/8", route: .direct)] {
            XCTAssertThrowsError(try VPNRoutingRules.decode(VPNRoutingRules(entries: [bad]).encoded()))
        }
    }

    private func node() throws -> VPNNode {
        try VPNNode(outbound: [
            "protocol": "vless",
            "settings": ["vnext": [["address": "vpn.example", "port": 443, "users": [["id": UUID().uuidString, "encryption": "none"]]]]],
            "streamSettings": ["network": "tcp", "security": "reality",
                               "realitySettings": ["serverName": "www.example.com", "publicKey": "key", "fingerprint": "chrome"]],
        ], index: 0)
    }

    private func config(_ rules: VPNRoutingRules) throws -> [String: Any] {
        let data = try VPNTunnelConfiguration.build(node: node(), descriptor: 9, addresses: ["192.0.2.10"], routing: rules)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testRulesWithoutDirectRoutesKeepProxyOnlyConfig() throws {
        let vpnOnly = VPNRoutingRules(entries: [VPNRoutingEntry(kind: .site, value: "a.example", route: .vpn)])
        let json = try config(vpnOnly)
        XCTAssertEqual((json["outbounds"] as? [Any])?.count, 1)
        XCTAssertNil((json["inbounds"] as? [[String: Any]])?.first?["sniffing"])
    }

    func testExceptionsProduceOrderedXrayRules() throws {
        var rules = VPNRoutingRules(defaultRoute: .vpn)
        try rules.upsert(VPNRoutingEntry(kind: .site, value: "bank.example", related: ["bank-api.example"], route: .direct))
        try rules.upsert(VPNRoutingEntry(kind: .site, value: "chat.bank.example", route: .vpn))
        try rules.upsert(VPNRoutingEntry(kind: .network, value: "10.0.0.0/8", route: .direct))
        let json = try config(rules)
        let outbounds = try XCTUnwrap(json["outbounds"] as? [[String: Any]])
        XCTAssertEqual(outbounds.map { $0["tag"] as? String }, ["proxy", "direct"])
        XCTAssertEqual(outbounds[1]["protocol"] as? String, "freedom")
        let sniffing = try XCTUnwrap((json["inbounds"] as? [[String: Any]])?.first?["sniffing"] as? [String: Any])
        XCTAssertEqual(sniffing["routeOnly"] as? Bool, true)
        let list = try XCTUnwrap((json["routing"] as? [String: Any])?["rules"] as? [[String: Any]])
        XCTAssertEqual(list.first?["port"] as? String, "53")
        XCTAssertEqual(list.first?["outboundTag"] as? String, "proxy")
        XCTAssertEqual(list[1]["ip"] as? [String], ["1.1.1.1"])
        XCTAssertEqual(list[1]["outboundTag"] as? String, "proxy")
        XCTAssertEqual(list[2]["domain"] as? [String], ["domain:chat.bank.example"])
        XCTAssertEqual(list[2]["outboundTag"] as? String, "proxy")
        XCTAssertEqual(list[3]["domain"] as? [String], ["domain:bank-api.example", "domain:bank.example"])
        XCTAssertEqual(list[3]["outboundTag"] as? String, "direct")
        XCTAssertEqual(list[4]["ip"] as? [String], ["10.0.0.0/8"])
        XCTAssertEqual(list.last?["outboundTag"] as? String, "proxy")
        XCTAssertNil(list.last?["domain"])
    }

    func testOnlyListedModeSendsTheRestDirect() throws {
        let rules = VPNRoutingRules(defaultRoute: .direct, entries: [VPNRoutingEntry(kind: .site, value: "a.example", route: .vpn)])
        let list = try XCTUnwrap((try config(rules)["routing"] as? [String: Any])?["rules"] as? [[String: Any]])
        XCTAssertEqual(list.last?["outboundTag"] as? String, "direct")
        XCTAssertEqual(rules.decision(for: "b.example").route, .direct)
    }
}

final class VPNTrafficObservationTests: XCTestCase {
    func testParsesVerifiedXrayDetourLines() {
        let direct = VPNTrafficLog.parse("2026/11/27 22:02:27.793677 [Info] [1433598289] app/dispatcher: taking detour [direct] for [tcp:www.example.com:443]")
        XCTAssertEqual(direct?.domain, "example.com")
        XCTAssertEqual(direct?.route, .direct)
        XCTAssertEqual(VPNTrafficLog.parse("[Info] [1] app/dispatcher: taking detour [proxy] for [udp:api.example.org:443]")?.route, .vpn)
        XCTAssertNil(VPNTrafficLog.parse("[Info] [1] app/dispatcher: taking detour [proxy] for [tcp:184.30.157.36:443]"))
        XCTAssertNil(VPNTrafficLog.parse("[Info] [1] app/dispatcher: taking detour [proxy] for [tcp:[2001:db8::1]:443]"))
        XCTAssertNil(VPNTrafficLog.parse("[Info] [1] app/dispatcher: sniffed domain: www.example.com"))
        XCTAssertNil(VPNTrafficLog.parse("[Info] [1] app/dispatcher: taking detour [other] for [tcp:a.example:443]"))
    }

    func testBufferDeduplicatesAndPagesByCursor() {
        var buffer = VPNTrafficBuffer()
        let t = Date(timeIntervalSince1970: 0)
        buffer.record(domain: "a.example", route: .vpn, at: t)
        buffer.record(domain: "a.example", route: .vpn, at: t.addingTimeInterval(1))
        buffer.record(domain: "a.example", route: .direct, at: t.addingTimeInterval(1))
        buffer.record(domain: "a.example", route: .vpn, at: t.addingTimeInterval(6))
        let first = buffer.reply(after: 0)
        XCTAssertEqual(first.events.count, 3)
        XCTAssertEqual(buffer.reply(after: first.cursor).events.count, 0)
        XCTAssertEqual(buffer.reply(after: 1_000).events.count, 3, "stale cursor from a previous provider starts over")
        XCTAssertEqual(buffer.reply(after: 0, limit: 2).cursor, 2)
    }

    func testCommandsAreDistinctFromServerChanges() throws {
        let update = VPNRoutingUpdate(rules: VPNRoutingRules(entries: [VPNRoutingEntry(kind: .site, value: "a.example", route: .direct)]), observeTraffic: true)
        XCTAssertEqual(VPNProviderCommand.decode(try VPNProviderCommand.routing(update).encoded())?.routing, update)
        XCTAssertEqual(VPNProviderCommand.decode(try VPNProviderCommand.traffic(after: 7).encoded())?.trafficAfter, 7)
        XCTAssertNil(VPNProviderCommand.decode(Data("status".utf8)))
        XCTAssertNil(VPNProviderCommand.decode(Data(#"{"nodeID":"x","reference":"","addresses":[]}"#.utf8)))
        XCTAssertNil(VPNProviderCommand.decode(Data(#"{"trafficAfter":1,"routing":{"rules":{"defaultRoute":"vpn","entries":[]},"observeTraffic":false}}"#.utf8)))
        XCTAssertTrue(update.observes)
        XCTAssertFalse(VPNRoutingUpdate(rules: VPNRoutingRules(), observeTraffic: true).observes)
    }
}
