import Foundation

/// A connection the tunnel saw: the site name read from TLS/HTTP/QUIC and where it was sent.
public struct VPNTrafficEvent: Codable, Equatable, Sendable {
    public var time: Date
    public var domain: String
    public var route: VPNRoute

    public init(time: Date, domain: String, route: VPNRoute) {
        self.time = time; self.domain = domain; self.route = route
    }
}

/// The browser's active tab switched to a page on `host`.
public struct VPNTabVisit: Equatable, Sendable {
    public var time: Date
    public var host: String

    public init(time: Date, host: String) { self.time = time; self.host = host }
}

/// "sberbank.ru also loads these domains, which currently go another way."
public struct VPNSiteSuggestion: Equatable, Sendable, Identifiable {
    public struct Candidate: Equatable, Sendable {
        public var domain: String
        public var currentRoute: VPNRoute
        /// Share of visits to the site in which the domain appeared, 0…1.
        public var confidence: Double
        /// Recommended to tick by default; shared trackers and one-off hits are not.
        public var preselected: Bool
        /// Seen next to several unrelated sites (analytics, fonts, ad networks).
        public var shared: Bool
    }

    public var site: String
    public var siteRoute: VPNRoute
    public var entryID: UUID?
    public var visits: Int
    public var candidates: [Candidate]
    public var id: String { site }
}

/// Correlates tab changes with the connections that follow them. Pure and in memory: callers decide retention.
public struct VPNRoutingSuggester {
    /// Connections opened this long after a tab change are attributed to that page.
    public var window: TimeInterval = 20
    /// Domains attributed to this many distinct sites are treated as shared infrastructure.
    public var sharedThreshold = 3

    public init() {}

    public func suggestions(events: [VPNTrafficEvent], visits: [VPNTabVisit], rules: VPNRoutingRules) -> [VPNSiteSuggestion] {
        let tabs = visits.compactMap { visit -> VPNTabVisit? in
            guard let host = try? VPNRoutingDomain.normalize(visit.host) else { return nil }
            return VPNTabVisit(time: visit.time, host: host)
        }.sorted { $0.time < $1.time }
        let sorted = events.sorted { $0.time < $1.time }
        // site key → (visit count, domain → visits it appeared in, domain → last route)
        var visitCount: [String: Int] = [:]
        var appearances: [String: [String: Int]] = [:]
        var routes: [String: VPNRoute] = [:]
        var sitesPerDomain: [String: Set<String>] = [:]
        for (index, tab) in tabs.enumerated() {
            let site = siteKey(tab.host, rules: rules)
            let end = min(tab.time.addingTimeInterval(window), index + 1 < tabs.count ? tabs[index + 1].time : .distantFuture)
            visitCount[site, default: 0] += 1
            var seen = Set<String>()
            for event in sorted where event.time >= tab.time.addingTimeInterval(-1) && event.time < end {
                guard let domain = try? VPNRoutingDomain.normalize(event.domain), !belongs(domain, to: site, rules: rules),
                      seen.insert(domain).inserted else { continue }
                appearances[site, default: [:]][domain, default: 0] += 1
                routes[domain] = event.route
                sitesPerDomain[domain, default: []].insert(site)
            }
        }
        return appearances.compactMap { site, domains in
            let decision = rules.decision(for: site)
            let visits = visitCount[site] ?? 1
            let candidates = domains.compactMap { domain, count -> VPNSiteSuggestion.Candidate? in
                let current = routes[domain] ?? rules.decision(for: domain).route
                // Only domains that travel differently from the site are worth a change.
                guard current != decision.route else { return nil }
                let shared = (sitesPerDomain[domain]?.count ?? 0) >= sharedThreshold
                let confidence = Double(count) / Double(visits)
                let related = looksRelated(domain, to: site)
                let preselected = !shared && (related || (count >= 2 && confidence >= 0.5))
                return .init(domain: domain, currentRoute: current, confidence: confidence, preselected: preselected, shared: shared)
            }.sorted { ($0.preselected ? 1 : 0, $0.confidence, $1.domain) > ($1.preselected ? 1 : 0, $1.confidence, $0.domain) }
            guard !candidates.isEmpty else { return nil }
            return VPNSiteSuggestion(site: site, siteRoute: decision.route, entryID: decision.entryID, visits: visits, candidates: candidates)
        }.sorted { $0.site < $1.site }
    }

    /// The configured site covering `host`, or the host's last two labels when no rule exists yet.
    private func siteKey(_ host: String, rules: VPNRoutingRules) -> String {
        if let id = rules.decision(for: host).entryID, let entry = rules.entries.first(where: { $0.id == id }), entry.kind == .site {
            return entry.value
        }
        let labels = host.split(separator: ".")
        return labels.count > 2 ? labels.suffix(2).joined(separator: ".") : host
    }

    private func belongs(_ domain: String, to site: String, rules: VPNRoutingRules) -> Bool {
        if domain == site || domain.hasSuffix("." + site) { return true }
        guard let entry = rules.active.first(where: { $0.kind == .site && $0.value == site }) else { return false }
        return entry.domains.contains { domain == $0 || domain.hasSuffix("." + $0) }
    }

    /// `sberbank.ru` ↔ `sber-cdn.ru`, `ytimg.com` is not caught here (needs visits).
    private func looksRelated(_ domain: String, to site: String) -> Bool {
        guard let name = site.split(separator: ".").first.map(String.init), name.count >= 4 else { return false }
        let stem = String(name.prefix(4))
        return domain.split(separator: ".").dropLast().contains { $0.contains(stem) }
    }
}
