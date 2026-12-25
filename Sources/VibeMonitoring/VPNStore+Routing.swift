import AppKit
import Foundation
import Network
import NetworkExtension
import UserNotifications
import VibeMonitoringCore

// MARK: - Split routing

extension VPNStore {
    var routingUpdate: VPNRoutingUpdate { VPNRoutingUpdate(rules: routing, observeTraffic: observeTraffic) }

    static var supportDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("VibeMonitoring")
    }

    func loadRoutingAndHistory() {
        if let data = UserDefaults.standard.data(forKey: "vpnRouting"), let value = try? VPNRoutingUpdate.decode(data) {
            routing = value.rules
            observeTraffic = value.observeTraffic
        }
        if let data = try? Data(contentsOf: Self.supportDirectory.appendingPathComponent("vpn-history.json")),
           let value = try? VPNHealthHistory.decode(data) { history = value }
        if observeTraffic { tabs.start() }
    }

    func addRule(_ input: String, route: VPNRoute) throws {
        var next = routing
        try next.upsert(try VPNRoutingEntry.parse(input, route: route))
        setRouting(next)
    }

    func updateEntry(_ id: UUID, _ change: (inout VPNRoutingEntry) -> Void) {
        guard let index = routing.entries.firstIndex(where: { $0.id == id }) else { return }
        var next = routing
        change(&next.entries[index])
        setRouting(next)
    }

    func removeEntry(_ id: UUID) {
        var next = routing
        next.entries.removeAll { $0.id == id }
        setRouting(next)
    }

    func addRelated(_ input: String, to id: UUID) throws {
        let domain = try VPNRoutingDomain.normalize(input)
        updateEntry(id) { entry in if entry.value != domain, !entry.related.contains(domain) { entry.related.append(domain) } }
    }

    func setDefaultRoute(_ route: VPNRoute) {
        var next = routing
        next.defaultRoute = route
        setRouting(next)
    }

    func setObserveTraffic(_ value: Bool) {
        observeTraffic = value
        if value { tabs.start() } else {
            tabs.stop(); observedTraffic = []; suggestions = []; trafficCursor = 0
        }
        setRouting(routing)
    }

    /// Saves immediately; applies to the running tunnel after a short pause so quick edits restart the core once.
    func setRouting(_ next: VPNRoutingRules) {
        guard (try? VPNRoutingRules.decode(next.encoded())) != nil else {
            routingIssue = "Routing rules are invalid or exceed the supported limit. The previous rules were kept."
            return
        }
        routing = next
        routingIssue = nil
        if let data = try? routingUpdate.encoded() { UserDefaults.standard.set(data, forKey: "vpnRouting") }
        refreshSuggestions()
        guard !demo else { return }
        routingApply?.cancel()
        routingApply = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled else { return }
            await self?.applyRouting()
        }
    }

    /// Order matters for the lock: open direct egress before the tunnel sends anything direct,
    /// and close it only after the tunnel stopped doing so.
    func applyRouting() async {
        while busy {
            do { try await Task.sleep(nanoseconds: 300_000_000) } catch { return }
        }
        guard !Task.isCancelled else { return }
        let update = routingUpdate
        guard let manager = try? await loadManager(),
              let configuration = manager.protocolConfiguration as? NETunnelProviderProtocol else { return } // used on next connect
        guard !Task.isCancelled, !busy else { return }
        busy = true
        applyingRouting = true
        defer { busy = false; applyingRouting = false }
        let needsEgress = !update.rules.isFullTunnel
        let policy = networkLock.policy
        let hadEgress = policy?.directEgress ?? false
        let session = manager.connection.status == .connected ? manager.connection as? NETunnelProviderSession : nil
        do {
            if needsEgress && !hadEgress, let policy, policy.mode == .protected {
                try await networkLock.apply(.init(mode: .protected, endpoints: policy.endpoints,
                                                  tunnelInterface: networkLock.health?.tunnelInterface ?? lastHealth?.interfaceName,
                                                  nodeID: policy.nodeID, directEgress: true))
            }
            var provider = configuration.providerConfiguration ?? [:]
            provider["routing"] = try update.encoded()
            configuration.providerConfiguration = provider
            manager.protocolConfiguration = configuration
            try await save(manager)
            if let session {
                let data = try await Self.providerReply(session, message: VPNProviderCommand.routing(update).encoded(), timeout: 10)
                let health = try JSONDecoder().decode(VPNProviderHealth.self, from: data)
                guard health.confirmsRouting(update) else { throw VPNError.providerUnavailable }
            }
            if !needsEgress && hadEgress, let current = networkLock.policy, current.mode == .protected {
                try await networkLock.apply(.init(mode: .protected, endpoints: current.endpoints,
                                                  tunnelInterface: networkLock.health?.tunnelInterface ?? lastHealth?.interfaceName,
                                                  nodeID: current.nodeID, directEgress: false))
            }
        } catch {
            // An unconfirmed update must not leave broad physical egress enabled.
            if let current = networkLock.policy, current.mode == .protected, current.directEgress {
                try? await networkLock.apply(.init(mode: .protected, endpoints: current.endpoints,
                                                  tunnelInterface: networkLock.health?.tunnelInterface,
                                                  nodeID: current.nodeID, directEgress: false))
            }
            routingIssue = needsEgress && !hadEgress && networkLock.policy?.directEgress != true
                ? "The network lock did not confirm direct routes. Update the network lock component; until then direct sites stay blocked."
                : "Routing was saved but not confirmed by the running VPN. Reconnect to apply it."
        }
    }

    // MARK: Suggestions

    func refreshSuggestions() {
        guard observeTraffic else { suggestions = []; return }
        suggestions = VPNRoutingSuggester().suggestions(events: observedTraffic, visits: tabs.visits, rules: routing)
            .compactMap { suggestion in
                var value = suggestion
                value.candidates.removeAll { dismissedSuggestions.contains(suggestion.site + " " + $0.domain) }
                return value.candidates.isEmpty ? nil : value
            }
    }

    /// Adds the chosen domains to the site's rule, creating the rule with the site's current route if needed.
    func accept(_ suggestion: VPNSiteSuggestion, domains: [String]) {
        var next = routing
        if let id = suggestion.entryID, let index = next.entries.firstIndex(where: { $0.id == id }) {
            for domain in domains where !next.entries[index].related.contains(domain) { next.entries[index].related.append(domain) }
        } else {
            try? next.upsert(VPNRoutingEntry(kind: .site, value: suggestion.site, related: domains, route: suggestion.siteRoute))
        }
        dismiss(suggestion, domains: suggestion.candidates.map(\.domain))
        setRouting(next)
    }

    func dismiss(_ suggestion: VPNSiteSuggestion, domains: [String]) {
        for domain in domains { dismissedSuggestions.insert(suggestion.site + " " + domain) }
        refreshSuggestions()
    }

    func addCurrentTab(route: VPNRoute) async throws -> String? {
        guard let host = await tabs.readNow() else { return nil }
        try addRule(host, route: route)
        return host
    }

    func loadDemoRouting() {
        let now = Date()
        let (rules, events, visits, history) = DemoData.routing(at: now)
        routing = rules
        observeTraffic = true
        observedTraffic = events
        self.history = history
        stability = VPNStability.assess(history, nodeID: "demo-nl", now: now)
        suggestions = VPNRoutingSuggester().suggestions(events: events, visits: visits, rules: rules)
        failover = .suggest(nodeID: "demo-de", reason: "The last 3 checks through this server failed.")
    }
}

// MARK: - Stability monitoring

extension VPNStore {
    static let checkInterval: TimeInterval = 30

    func startMonitoring() {
        // With includeAllNetworks every app path runs over our utun, so a monitor that excludes tunnels sees
        // "no network" for as long as the VPN is on. Look at the full path and the physical links it rides on.
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let available = path.status == .satisfied
                && [.wifi, .wiredEthernet, .cellular].contains { path.usesInterfaceType($0) }
            Task { @MainActor in
                self?.pathAvailable = available
                self?.updateNetworkAvailability()
            }
        }
        monitor.start(queue: DispatchQueue(label: "dev.vibemonitoring.path"))
        pathMonitor = monitor
        // After sleep, verify the tunnel within seconds instead of at the next regular check.
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.invalidateAccess(sleeping: true) }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.invalidateAccess(sleeping: false)
                self?.lastCheck = Date().addingTimeInterval(-Self.checkInterval + 6)
            }
        }
        monitorTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.monitorTick()
                try? await Task.sleep(nanoseconds: 4_000_000_000)
            }
        }
    }

    /// The provider sees the physical network directly; trust it while it answers, else the app's path monitor.
    func updateNetworkAvailability() {
        // Only a fresh provider report counts; a stale one could pin "no network" after the provider stopped answering.
        let fresh = lastHealthAt.map { Date().timeIntervalSince($0) < 10 } ?? false
        let available = (fresh ? lastHealth?.physicalNetwork : nil) ?? pathAvailable
        guard available != networkAvailable else { return }
        networkAvailable = available
        record(.init(time: Date(), kind: available ? .networkChanged : .networkLost,
                     detail: available ? "Network available" : "No network"))
    }

    func record(_ event: VPNHealthEvent) {
        history.append(event)
        if historySavedAt.map({ Date().timeIntervalSince($0) > 60 }) ?? true { saveHistory() }
    }

    func saveHistory() {
        historySavedAt = Date()
        guard !demo, let data = try? JSONEncoder().encode(history) else { return }
        try? FileManager.default.createDirectory(at: Self.supportDirectory, withIntermediateDirectories: true)
        try? data.write(to: Self.supportDirectory.appendingPathComponent("vpn-history.json"), options: [.atomic])
    }

    func clearHistory() { history = VPNHealthHistory(); stability = nil; saveHistory() }

    private func monitorTick() async {
        guard !demo, !sleeping else { return }
        if observeTraffic, state == .connected, !routing.isFullTunnel { await pollTraffic() }
        guard requested, !busy, networkLock.policy?.mode == .protected,
              !networkLock.disabledOutsideApp, let nodeID = subscription?.selectedID else {
            stability = nil; failover = .none; return
        }
        updateNetworkAvailability()
        noteProviderEvents(nodeID: nodeID)
        if recoverIfNeeded(nodeID: nodeID) { return }
        if lastCheck.map({ Date().timeIntervalSince($0) >= Self.checkInterval }) ?? true {
            lastCheck = Date()
            await runCheck(nodeID: nodeID)
            if recoverIfNeeded(nodeID: nodeID) { return }
        }
        evaluateFailover(nodeID: nodeID)
    }

    /// Escalation above the provider's in-place restarts: a full reconnect, rate limited by `VPNReconnectPolicy`.
    /// Server failover follows through the regular stability assessment when reconnects do not help.
    private func recoverIfNeeded(nodeID: String) -> Bool {
        guard networkAvailable, !busy else { return false }
        // The extension stopped answering while macOS still reports the tunnel up (about 20 s of polls).
        if providerTimeouts >= VPNReconnectPolicy.unresponsivePolls {
            providerTimeouts = 0
            reconnectTunnel(reason: "provider-unresponsive"); return reconnecting
        }
        // The provider runs but the lock refuses or lost its binding: rebind under the same protected policy,
        // then reconnect. Not when the user disabled the filter in macOS (that needs an explicit retry).
        let lockStuck = lastHealth != nil && networkLock.policy?.mode == .protected && networkLock.policy?.nodeID == nodeID
            && !networkLock.disabledOutsideApp
            && (lastHealth?.issue == "network-lock-unconfirmed" || !networkLock.confirmed
                || networkLock.health?.tunnelInterface != lastHealth?.interfaceName)
        if lockStuck {
            if lockUnconfirmedSince == nil { lockUnconfirmedSince = Date() }
            switch VPNLockRecovery.step(unconfirmedSince: lockUnconfirmedSince, lastRebind: lastLockRebind) {
            case .wait: break
            case .rebind:
                rebindLock(nodeID: nodeID); return busy
            case .reconnect:
                reconnectTunnel(reason: "lock-unconfirmed")
                if reconnecting { lockUnconfirmedSince = nil; lastLockRebind = nil }
                return reconnecting
            }
        } else { lockUnconfirmedSince = nil }
        if state == .blocked, networkLock.confirmed, networkLock.policy?.nodeID == nodeID {
            // Requested but the tunnel is down (after a reboot, a crash or a failed start): bring it back.
            reconnectTunnel(reason: "tunnel-stopped"); return reconnecting
        }
        guard state == .connected else { return false }
        if lastHealth?.needsReconnect == true { reconnectTunnel(reason: "no-traffic"); return reconnecting }
        let assessment = VPNStability.assess(history, nodeID: nodeID, networkAvailable: networkAvailable)
        let since = history.events.last { $0.kind == .reconnect && $0.nodeID == nodeID }?.time ?? .distantPast
        let failed = history.since(since).filter { $0.nodeID == nodeID && $0.kind == .checkFailed }.count
        if assessment.consecutiveFailures >= 2, failed >= 2 { reconnectTunnel(reason: "checks-failed"); return reconnecting }
        return false
    }

    private func pollTraffic() async {
        guard let manager = try? await loadManager(), let session = manager.connection as? NETunnelProviderSession,
              let message = try? VPNProviderCommand.traffic(after: trafficCursor).encoded(),
              let data = try? await Self.providerReply(session, message: message, timeout: 3, limit: 512 * 1024),
              let reply = try? JSONDecoder().decode(VPNTrafficReply.self, from: data) else { return }
        trafficCursor = reply.cursor
        let cutoff = Date().addingTimeInterval(-30 * 60)
        observedTraffic = (observedTraffic + reply.events).filter { $0.time >= cutoff }.suffix(5_000).map { $0 }
        tabs.forget(before: cutoff)
        refreshSuggestions()
    }

    private func noteProviderEvents(nodeID: String) {
        let issue = lastHealth?.issue
        let ignored: Set<String> = ["server-switching", "routing-update", "network-lock-unconfirmed"]
        if let issue, issue != lastProviderIssue, !ignored.contains(issue) {
            record(.init(time: Date(), kind: .tunnelIssue, nodeID: nodeID, detail: issue))
        }
        lastProviderIssue = issue
        if let starts = lastHealth?.diagnostics?.coreStarts {
            if let previous = lastCoreStarts, starts > previous,
               ![.serverSwitch, .routingChange].contains(lastHealth?.diagnostics?.lastRestart) {
                record(.init(time: Date(), kind: .tunnelRestart, nodeID: nodeID, detail: lastHealth?.diagnostics?.lastRestart?.rawValue))
            }
            lastCoreStarts = starts
        }
    }

    private func runCheck(nodeID: String) async {
        guard networkAvailable else { return }
        guard state == .connected else {
            if state == .blocked {
                record(.init(time: Date(), kind: .checkFailed, nodeID: nodeID, detail: "VPN reconnecting"))
            }
            return
        }
        guard routing.isFullTunnel || lastHealth?.confirmsRouting(routingUpdate) == true else { return }
        let checkedRouting = routingUpdate
        let result = await VPNConnectivityCheck.checkHTTPS("Check", url: VPNTunnelConfiguration.healthCheckURL)
        // The server may have changed during the request; attribute the result only if it did not.
        guard requested, !busy, state == .connected, subscription?.selectedID == nodeID,
              routingUpdate == checkedRouting else { return }
        record(.init(time: Date(), kind: result.passed ? .checkPassed : .checkFailed, nodeID: nodeID,
                     milliseconds: result.passed ? result.milliseconds : nil,
                     detail: result.passed ? nil : result.detail?.components(separatedBy: " · ").first ?? "Failed"))
    }

    private func evaluateFailover(nodeID: String) {
        guard requested, !busy, subscription?.selectedID == nodeID, [.connected, .blocked].contains(state) else {
            stability = nil; failover = .none; return
        }
        let assessment = VPNStability.assess(history, nodeID: nodeID, networkAvailable: networkAvailable)
        stability = assessment
        let candidates = subscription?.failoverCandidates ?? []
        let action = VPNFailoverPolicy(autoSwitch: autoSwitch)
            .decide(stability: assessment, history: history, candidates: candidates, lastWarning: lastWarning)
        switch action {
        case .none:
            if assessment.level <= .stable { failover = .none }
        case .warn(let text):
            lastWarning = Date()
            failover = action
            notify("VPN connection is unstable", text)
        case .suggest(_, let reason):
            if failover != action { notify("VPN server is not responding", reason + " Open VibeMonitoring to switch.") }
            lastWarning = Date()
            failover = action
        case .switchTo(let next, let reason):
            guard let value = subscription, let node = value.nodes.first(where: { $0.id == next }) else { return }
            record(.init(time: Date(), kind: .autoSwitch, nodeID: next, detail: node.name))
            notify("Switching VPN server", "\(reason) Trying \(node.name); waiting for confirmation.")
            failover = .none
            switchServer(node, subscription: value)
        }
    }

    func acceptFailoverSuggestion() {
        guard case .suggest(let next, _) = failover, subscription?.failoverCandidates.contains(next) == true else { return }
        failover = .none
        select(next)
    }

    func dismissFailover() { failover = .none; lastWarning = Date() }

    func nodeName(_ id: String?) -> String {
        guard let id else { return "—" }
        if demo { return DemoData.vpnServers.first { $0.id == id }?.name ?? id }
        return subscription?.nodes.first { $0.id == id }?.name ?? "Removed server"
    }

    private func notify(_ title: String, _ body: String) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "vpn-" + title, content: content, trigger: nil))
        }
    }
}
