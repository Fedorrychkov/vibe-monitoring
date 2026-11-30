import Foundation
import XCTest
@testable import VibeMonitoringCore

final class VPNRoutingSuggestionTests: XCTestCase {
    private func t(_ s: Double) -> Date { Date(timeIntervalSince1970: 1_000 + s) }

    func testSuggestsDomainsLoadedByADirectSiteThatStillGoThroughVPN() throws {
        var rules = VPNRoutingRules(defaultRoute: .vpn)
        try rules.upsert(VPNRoutingEntry(kind: .site, value: "bank.example", route: .direct))
        let visits = [VPNTabVisit(time: t(0), host: "online.bank.example"), VPNTabVisit(time: t(60), host: "news.example"),
                      VPNTabVisit(time: t(120), host: "https://bank.example/cards"), VPNTabVisit(time: t(180), host: "shop.example"),
                      VPNTabVisit(time: t(240), host: "blog.example")]
        var events: [VPNTrafficEvent] = []
        for start in [0.0, 120] {
            events += [VPNTrafficEvent(time: t(start + 0.2), domain: "online.bank.example", route: .direct),
                       VPNTrafficEvent(time: t(start + 1), domain: "api.payments-partner.example", route: .vpn),
                       VPNTrafficEvent(time: t(start + 2), domain: "static.bankcdn.example", route: .vpn),
                       VPNTrafficEvent(time: t(start + 3), domain: "metrics.tracker.example", route: .vpn)]
        }
        events.append(VPNTrafficEvent(time: t(1.5), domain: "once.example", route: .vpn))
        for start in [60.0, 180, 240] { events.append(VPNTrafficEvent(time: t(start + 1), domain: "metrics.tracker.example", route: .vpn)) }
        // Outside the attribution window: not linked to the bank.
        events.append(VPNTrafficEvent(time: t(30), domain: "late.example", route: .vpn))

        let result = VPNRoutingSuggester().suggestions(events: events, visits: visits, rules: rules)
        let bank = try XCTUnwrap(result.first { $0.site == "bank.example" })
        XCTAssertEqual(bank.visits, 2)
        XCTAssertEqual(bank.siteRoute, .direct)
        let byDomain = Dictionary(uniqueKeysWithValues: bank.candidates.map { ($0.domain, $0) })
        XCTAssertNil(byDomain["online.bank.example"], "already covered")
        XCTAssertNil(byDomain["late.example"])
        XCTAssertEqual(byDomain["api.payments-partner.example"]?.preselected, true, "seen on every visit")
        XCTAssertEqual(byDomain["static.bankcdn.example"]?.preselected, true)
        XCTAssertEqual(byDomain["metrics.tracker.example"]?.shared, true)
        XCTAssertEqual(byDomain["metrics.tracker.example"]?.preselected, false)
        XCTAssertEqual(byDomain["once.example"]?.preselected, false)
        XCTAssertEqual(byDomain["once.example"]?.confidence, 0.5)
        // Sites without rules travel through VPN like their trackers: nothing to suggest.
        XCTAssertNil(result.first { $0.site == "news.example" })
    }

    func testNameSimilarityPreselectsOnFirstVisitAndRelatedDomainsAreCovered() throws {
        var rules = VPNRoutingRules(defaultRoute: .direct)
        try rules.upsert(VPNRoutingEntry(kind: .site, value: "videosite.example", related: ["vscdn.example"], route: .vpn))
        let events = [VPNTrafficEvent(time: t(1), domain: "img.videosite-static.example", route: .direct),
                      VPNTrafficEvent(time: t(1), domain: "edge.vscdn.example", route: .vpn)]
        let result = VPNRoutingSuggester().suggestions(events: events, visits: [VPNTabVisit(time: t(0), host: "videosite.example")], rules: rules)
        XCTAssertEqual(result.first?.candidates.map(\.domain), ["img.videosite-static.example"])
        XCTAssertEqual(result.first?.candidates.first?.preselected, true)
        XCTAssertNotNil(result.first?.entryID)
    }
}
