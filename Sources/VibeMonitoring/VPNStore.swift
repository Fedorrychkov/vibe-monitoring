import Combine
import AppKit
import Foundation
import NetworkExtension
import SwiftUI
import SystemExtensions
import VibeMonitoringCore
import os
#if VIBE_VPN
import VibeXray
#endif

@MainActor
final class VPNStore: NSObject, ObservableObject, OSSystemExtensionRequestDelegate {
    @Published private(set) var subscription: VPNSubscription?
    @Published private(set) var state: VPNProtectionState = .unavailable
    @Published private(set) var issue: String?
    @Published var busy = false {
        didSet { if busy { networkEpoch &+= 1; verifiedAt = nil; publishAccess() } }
    }
    @Published private(set) var installed = false
    @Published private(set) var registeredBuild: String?
    @Published private(set) var requested = false
    @Published private(set) var providerDiagnostics: VPNProviderDiagnostics?
    @Published private(set) var traffic: VPNTrafficRate?
    @Published private(set) var networkReport: VPNConnectivityReport?
    @Published private(set) var networkReportContext = ""
    @Published private(set) var checkingNetwork = false
    @Published private(set) var probingServers = false
    @Published private(set) var serverResultsAt: Date?
    @Published private(set) var serverResults: [String: VPNServerProbeResult] = [:]
    private var trafficSample: VPNTrafficSample?
    // Split routing
    @Published var routing = VPNRoutingRules()
    @Published var observeTraffic = false
    @Published var routingIssue: String?
    @Published var applyingRouting = false
    @Published var observedTraffic: [VPNTrafficEvent] = []
    @Published var suggestions: [VPNSiteSuggestion] = []
    var dismissedSuggestions: Set<String> = []
    let tabs = BrowserTabWatcher()
    var trafficCursor = 0
    var routingApply: Task<Void, Never>?
    // Stability monitoring and failover
    @Published var autoSwitch = UserDefaults.standard.bool(forKey: "vpnAutoSwitch") {
        didSet { UserDefaults.standard.set(autoSwitch, forKey: "vpnAutoSwitch") }
    }
    @Published var history = VPNHealthHistory()
    @Published var stability: VPNStability?
    @Published var failover: VPNFailoverAction = .none
    @Published var networkAvailable = true
    @Published private(set) var reconnecting = false
    /// The app's own path view; the provider's physical-network report wins while the tunnel answers.
    var pathAvailable = true
    var lastHealthAt: Date?
    /// Consecutive status polls the provider did not answer while macOS reported the tunnel up.
    var providerTimeouts = 0
    var lockUnconfirmedSince: Date?
    var lastLockRebind: Date?
    var wakeObserver: NSObjectProtocol?
    var sleepObserver: NSObjectProtocol?
    var sleeping = false
    var accessChanged: (() -> Void)?
    private var lastAccess = false
    private func publishAccess() {
        let next = mayPollServices
        guard lastAccess != next else { return }
        lastAccess = next
        accessChanged?()
    }
    var lastWarning: Date?
    var lastCheck: Date?
    var lastProviderIssue: String?
    var lastCoreStarts: Int?
    var historySavedAt: Date?
    var monitorTask: Task<Void, Never>?
    var pathMonitor: AnyObject?
    var lastHealth: VPNProviderHealth?
    let networkLock: NetworkLockStore
    private var lockObservation: AnyCancellable?
    let demo: Bool
    private var polling: Task<Void, Never>?
    private var activation: OSSystemExtensionRequest?
    private var refreshing = false
    private var networkEpoch = 0
    private var verifiedAt: Date?
    // Suppress new automatic network requests until both saved OS configurations have been read.
    var mayPollServices: Bool {
        guard !demo, !sleeping else { return false }
        if !signed { return !requested && !networkLock.wantsLock }
        guard !busy, let verifiedAt, (0...12).contains(Date().timeIntervalSince(verifiedAt)) else { return false }
        if requested { return state == .connected && networkLock.confirmed && networkLock.policy?.mode == .protected }
        return state == .off && networkLock.resume(requested: false, profileEnabled: false) == .direct
    }

    func invalidateAccess(sleeping: Bool) {
        self.sleeping = sleeping
        networkEpoch &+= 1
        verifiedAt = nil
        networkLock.invalidate()
        publishAccess()
        lastHealth = nil; lastHealthAt = nil
        traffic = nil; trafficSample = nil
        if requested || networkLock.wantsLock { state = .unverified }
    }
    private let client = VPNSubscriptionClient()
    private let signed: Bool

    static var includesVPN: Bool {
        #if VIBE_VPN
        return true
        #else
        return false
        #endif
    }

    var engineAvailable: Bool { Self.includesVPN }

    init(demo: Bool) {
        self.demo = demo
        networkLock = NetworkLockStore(demo: demo)
        signed = !demo && Self.includesVPN && VPNInstallation.signingReady
        super.init()
        lockObservation = networkLock.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        guard !demo else { state = .off; loadDemoRouting(); return }
        requested = UserDefaults.standard.bool(forKey: "vpnProtectionRequested")
        state = requested || networkLock.wantsLock ? .unverified : .off
        guard engineAvailable else { return }
        do { subscription = try VPNKeychain.loadSubscription() }
        catch { issue = "Saved subscription is unavailable. Unlock Keychain or import it again." }
        loadRoutingAndHistory()
        if signed {
            let query = OSSystemExtensionRequest.propertiesRequest(forExtensionWithIdentifier: VPNInstallation.providerID, queue: .main)
            query.delegate = self
            OSSystemExtensionManager.shared.submitRequest(query)
            polling = Task { [weak self] in
                while !Task.isCancelled {
                    await self?.refresh()
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                }
            }
            startMonitoring()
        }
    }

    deinit {
        polling?.cancel()
        monitorTask?.cancel()
        for token in [wakeObserver, sleepObserver].compactMap({ $0 }) {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
        }
    }

    func probeServers() {
        guard !demo, !probingServers, let nodes = subscription?.nodes else { return }
        probingServers = true
        Task {
            defer { probingServers = false }
            serverResults = [:]; serverResultsAt = nil
            // Three concurrent handshakes at most, only on explicit request.
            for offset in stride(from: 0, to: min(nodes.count, 200), by: 3) {
                let batch = Array(nodes[offset..<min(offset + 3, nodes.count, 200)])
                await withTaskGroup(of: (String, VPNServerProbeResult).self) { group in
                    for node in batch { group.addTask { (node.id, await VPNServerProbe.measure(host: node.host, port: node.port)) } }
                    for await (id, result) in group { serverResults[id] = result }
                }
            }
            serverResultsAt = Date()
            // With our VPN on, these connects end at the local tunnel stack and prove nothing about the servers.
            guard !requested else { return }
            for node in nodes {
                guard let result = serverResults[node.id] else { continue }
                record(.init(time: Date(), kind: result.reachable ? .checkPassed : .checkFailed, nodeID: node.id,
                             milliseconds: result.reachable ? result.milliseconds : nil, detail: "TCP"))
            }
        }
    }

    func checkNetwork() {
        guard !demo, !checkingNetwork else { return }
        checkingNetwork = true
        networkReport = nil
        let selection = subscription?.selectedID
        let initialState = state
        let context = state == .connected ? "Our VPN · " + (subscription?.selected?.name ?? "selected server")
            : "Current network · our VPN is not confirmed active; another VPN may carry this test"
        Task {
            let report = await VPNConnectivityCheck.run()
            networkReportContext = context + (selection != subscription?.selectedID || initialState != state ? " · network mode changed during test; repeat" : " · at test start")
            networkReport = report
            checkingNetwork = false
        }
    }

    func importSubscription(_ text: String) {
        guard !demo, !busy, !requested else { return }
        #if VIBE_VPN
        busy = true
        issue = nil
        Task {
            defer { busy = false }
            do {
                let url = try VPNSubscriptionClient.url(text)
                let value = try await XrayCore.fetchSubscription(url, client: client, previous: subscription)
                try VPNKeychain.saveSubscription(value)
                subscription = value
                failover = .none
                serverResults = [:]
                serverResultsAt = nil
            } catch { issue = error.localizedDescription }
        }
        #else
        issue = VPNError.engineMissing.localizedDescription
        #endif
    }

    func setTCPOnly(_ enabled: Bool, for id: String) {
        guard !demo, !busy, var value = subscription else { return }
        value.setTCPOnly(enabled, for: id)
        do {
            try VPNKeychain.saveSubscription(value)
            subscription = value
            failover = .none
        } catch { issue = VPNError.keychainUnavailable.localizedDescription }
    }

    func select(_ id: String) {
        guard !demo, !busy, var next = subscription, next.selectedID != id,
              let node = next.nodes.first(where: { $0.id == id }) else { return }
        failover = .none
        if requested {
            record(.init(time: Date(), kind: .manualSwitch, nodeID: id, detail: node.name))
            switchServer(node, subscription: next); return
        }
        next.selectedID = id
        do { try VPNKeychain.saveSubscription(next); subscription = next }
        catch { issue = VPNError.keychainUnavailable.localizedDescription }
    }

    /// `addresses` comes from the provider's DoH re-resolution when the cached ones went stale; otherwise the
    /// server is resolved normally (through the working tunnel).
    func switchServer(_ node: VPNNode, subscription next: VPNSubscription, addresses fresh: [String]? = nil) {
        busy = true
        issue = nil
        Task {
            defer { busy = false }
            let previousPolicy = networkLock.policy
            var policyChanged = false
            var committed = false
            var liveInterface: String?
            state = .connecting
            do {
                guard let manager = try await loadManager(), policyValid(manager),
                      manager.connection.status == .connected,
                      let configuration = manager.protocolConfiguration as? NETunnelProviderProtocol,
                      let session = manager.connection as? NETunnelProviderSession else { throw VPNError.providerUnavailable }
                guard networkLock.confirmed, previousPolicy?.mode == .protected,
                      previousPolicy?.nodeID == next.selectedID else { throw VPNError.providerUnavailable }
                let addresses: [String]
                if let fresh { addresses = try VPNTunnelConfiguration.validatedAddresses(fresh) }
                else { addresses = try await VPNEndpointResolver.resolve(node.host) }
                let reference = try await VPNCredentialClient.store(node)
                let endpoints = try addresses.map { try NetworkLockEndpoint(ip: $0, port: node.port) }
                let oldHealth = try JSONDecoder().decode(VPNProviderHealth.self, from: await Self.providerReply(session))
                guard oldHealth.nodeID == next.selectedID, oldHealth.running, !oldHealth.reasserting,
                      let interface = oldHealth.interfaceName else { throw VPNError.providerUnavailable }
                liveInterface = interface
                policyChanged = true
                try await networkLock.apply(.init(mode: .protected, endpoints: endpoints,
                                                  tunnelInterface: interface, nodeID: node.id,
                                                  directEgress: previousPolicy?.directEgress ?? false))
                let change = try VPNServerChange(nodeID: node.id, reference: reference, addresses: addresses)
                configuration.serverAddress = node.host
                configuration.passwordReference = reference
                var provider = configuration.providerConfiguration ?? [:]
                provider["nodeID"] = node.id
                provider["bootstrapAddresses"] = addresses
                configuration.providerConfiguration = provider
                manager.protocolConfiguration = configuration
                try await save(manager)
                committed = true
                var updated = next
                updated.selectedID = node.id
                subscription = updated
                // Persist the new intent before contacting the provider; a failed reply must never show old health as green.
                try VPNKeychain.saveSubscription(updated)
                state = .connecting
                let reply = try await Self.providerReply(session, message: JSONEncoder().encode(change), timeout: 10)
                let health = try JSONDecoder().decode(VPNProviderHealth.self, from: reply)
                guard health.nodeID == node.id, health.running, !health.reasserting,
                      let name = health.interfaceName, let policy = networkLock.policy else { throw VPNError.providerUnavailable }
                let filter = try await NetworkLockClient.status(binding: NetworkLockClient.binding(nodeID: node.id, interface: name))
                guard filter.confirms(policy), filter.tunnelInterface == name else { throw VPNError.providerUnavailable }
                record(.init(time: Date(), kind: .switchConfirmed, nodeID: node.id, detail: node.name))
                state = .connecting
            } catch {
                record(.init(time: Date(), kind: .switchFailed, nodeID: node.id, detail: "Server change not confirmed"))
                if policyChanged, !committed, let previousPolicy, previousPolicy.mode == .protected {
                    // Restore the old endpoints on the still-live interface; a rollback without it would
                    // drop the provider's binding and stall protected traffic until the next renewal.
                    let rollback = (try? previousPolicy.binding(liveInterface)) ?? previousPolicy
                    try? await networkLock.apply(rollback)
                }
                state = .unverified
                issue = "Server change was not confirmed. The protection request remains enabled."
            }
        }
    }

    func install() {
        guard !demo, !busy else { return }
        guard engineAvailable, signed else { issue = VPNError.signingRequired.localizedDescription; return }
        guard Bundle.main.bundleURL.resolvingSymlinksInPath().path.hasPrefix("/Applications/") else {
            issue = "Move the signed VPN app to /Applications before installing the network extension."
            return
        }
        busy = true
        issue = nil
        let request = OSSystemExtensionRequest.activationRequest(forExtensionWithIdentifier: VPNInstallation.providerID, queue: .main)
        activation = request
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    func enable() {
        guard !demo, !busy else { return }
        guard engineAvailable, signed, installed, networkLock.installed,
              let node = subscription?.selected else { issue = VPNError.signingRequired.localizedDescription; return }
        busy = true
        issue = nil
        Task {
            defer { busy = false }
            do {
                let manager = try await loadManager() ?? NETunnelProviderManager()
                let addresses: [String]
                if networkLock.wantsLock {
                    guard let saved = manager.protocolConfiguration as? NETunnelProviderProtocol,
                          saved.providerConfiguration?["nodeID"] as? String == node.id,
                          let cached = saved.providerConfiguration?["bootstrapAddresses"] as? [String] else {
                        issue = "This server has no cached endpoint addresses. Allow direct Internet explicitly to resolve it, or reconnect the previous server."
                        return
                    }
                    addresses = try VPNTunnelConfiguration.validatedAddresses(cached)
                } else { addresses = try await VPNEndpointResolver.resolve(node.host) }
                let reference = try await VPNCredentialClient.store(node)
                let endpoints = try addresses.map { try NetworkLockEndpoint(ip: $0, port: node.port) }
                let update = routingUpdate
                try await networkLock.apply(.init(mode: .protected, endpoints: endpoints, nodeID: node.id,
                                                  directEgress: !update.rules.isFullTunnel))
                let configuration = NETunnelProviderProtocol()
                configuration.providerBundleIdentifier = VPNInstallation.providerID
                configuration.serverAddress = node.host
                configuration.passwordReference = reference
                configuration.providerConfiguration = ["nodeID": node.id, "bootstrapAddresses": addresses,
                                                       "routing": try update.encoded()]
                configuration.includeAllNetworks = true
                configuration.enforceRoutes = true
                configuration.excludeLocalNetworks = false
                configuration.disconnectOnSleep = false
                if #available(macOS 13.3, *) { configuration.excludeAPNs = false; configuration.excludeCellularServices = false }
                if #available(macOS 14.4, *) { configuration.excludeDeviceCommunication = false }
                manager.protocolConfiguration = configuration
                manager.localizedDescription = "VibeMonitoring"
                manager.isEnabled = true
                // The independent lock handles a missing tunnel; On Demand would evict another VPN such as Happ.
                manager.onDemandRules = []
                manager.isOnDemandEnabled = false
                requested = true
                state = .connecting
                UserDefaults.standard.set(true, forKey: "vpnProtectionRequested")
                try await save(manager)
                try await reload(manager)
                guard policyValid(manager) else { throw VPNError.invalidConfiguration }
                try manager.connection.startVPNTunnel()
            } catch {
                state = .unverified
                let detail = (error as? VPNCredentialFailure)?.localizedDescription
                    ?? (error as? VPNError)?.localizedDescription
                    ?? "VPN configuration or connection failed (code \((error as NSError).code))."
                issue = detail + (requested ? " Protection is not confirmed; the protection request remains enabled."
                                          : " No VPN configuration was enabled.")
            }
        }
    }

    func pause() { setNetworkMode(.paused) }
    func allowDirect(quit: Bool = false) { setNetworkMode(.directAllowed, quit: quit) }

    private func setNetworkMode(_ mode: NetworkLockMode, quit: Bool = false) {
        guard !demo, !busy else { return }
        busy = true; issue = nil
        Task {
            defer { busy = false }
            do {
                try await VPNNetworkTransition.perform(mode: mode,
                    stopTunnel: { try await self.retireTunnel(remove: mode == .directAllowed) },
                    applyLock: { try await self.networkLock.apply(.init(mode: $0)) })
                requested = false
                UserDefaults.standard.set(false, forKey: "vpnProtectionRequested")
                state = mode == .paused ? .blocked : .off
                traffic = nil; trafficSample = nil
                if quit { NSApp.terminate(nil) }
            } catch {
                state = .unverified
                issue = networkLock.issue ?? "Network recovery was not confirmed. Retry Allow direct Internet, or open macOS VPN & Filters to disable only VibeMonitoring's VPN and Network Lock."
            }
        }
    }

    private func retireTunnel(remove: Bool) async throws {
        // Recovery handles every profile of ours, including duplicates left by an interrupted save or upgrade;
        // the strict single-profile check would otherwise make explicit unlock impossible.
        for manager in try await loadManagers() {
            manager.isOnDemandEnabled = false
            manager.onDemandRules = []
            manager.isEnabled = false
            try await save(manager)
            try await reload(manager)
            guard !manager.isEnabled, !manager.isOnDemandEnabled else { throw VPNError.invalidConfiguration }
            manager.connection.stopVPNTunnel()
            if remove {
                // Retire includeAllNetworks routing and stale session IPC; subscription and credentials stay in Keychain.
                try await withCheckedThrowingContinuation { (next: CheckedContinuation<Void, Error>) in
                    manager.removeFromPreferences { error in
                        if let error { next.resume(throwing: error) } else { next.resume() }
                    }
                }
            }
            for _ in 0..<40 {
                if [.invalid, .disconnected].contains(manager.connection.status) { break }
                try await Task.sleep(nanoseconds: 250_000_000)
            }
            guard [.invalid, .disconnected].contains(manager.connection.status) else {
                throw VPNError.providerUnavailable
            }
        }
        if remove { guard try await loadManagers().isEmpty else { throw VPNError.providerUnavailable } }
        Logger(subsystem: "dev.vibemonitoring.app", category: "network-mode")
            .notice("Own VPN retired; profile removed: \(remove, privacy: .public)")
    }

    /// Restarts the whole tunnel (new provider process, new utun) without touching the lock: the network stays
    /// blocked except for the server until the new tunnel binds. Automatic attempts are rate limited.
    func reconnectTunnel(reason: String, manual: Bool = false) {
        guard !demo, !busy, requested, let nodeID = subscription?.selectedID,
              networkLock.confirmed, networkLock.policy?.mode == .protected,
              networkLock.policy?.nodeID == nodeID else { return }
        guard manual || VPNReconnectPolicy().allows(history: history, nodeID: nodeID) else { return }
        busy = true; reconnecting = true
        Logger(subsystem: "dev.vibemonitoring.app", category: "recovery").notice("Reconnecting tunnel; reason \(reason, privacy: .public)")
        Task {
            // A stale cached server address survives any reconnect. While the provider still answers, ask it to
            // re-resolve over DoH; a different answer is applied as an in-place server change under the lock.
            if !["tunnel-stopped", "provider-unresponsive"].contains(reason),
               VPNServerAddressRefresh.allowed(history: history, nodeID: nodeID), let value = subscription,
               let node = value.selected, node.id == nodeID, let fresh = await refreshedServerAddresses() {
                Logger(subsystem: "dev.vibemonitoring.app", category: "recovery").notice("Server address changed; updating endpoints")
                record(VPNReconnectPolicy.event(reason: reason, nodeID: nodeID, addressChanged: true))
                busy = false; reconnecting = false
                switchServer(node, subscription: value, addresses: fresh)
                return
            }
            defer { busy = false; reconnecting = false }
            // Recorded only now, when a full reconnect really happens, so address updates never use up the budget.
            record(VPNReconnectPolicy.event(reason: reason, nodeID: nodeID, addressChanged: false))
            do {
                guard let manager = try await loadManager(), policyValid(manager),
                      (manager.protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration?["nodeID"] as? String == nodeID
                else { throw VPNError.providerUnavailable }
                if ![.disconnected, .invalid].contains(manager.connection.status) {
                    manager.connection.stopVPNTunnel()
                    // A hung provider is killed by macOS after its stop timeout; wait for that before starting.
                    for _ in 0..<120 where ![.disconnected, .invalid].contains(manager.connection.status) {
                        try await Task.sleep(nanoseconds: 250_000_000)
                    }
                }
                try manager.connection.startVPNTunnel()
                for _ in 0..<80 where manager.connection.status != .connected { try await Task.sleep(nanoseconds: 250_000_000) }
                guard manager.connection.status == .connected else { throw VPNError.providerUnavailable }
                providerTimeouts = 0
                // Verify through the new tunnel soon instead of waiting for the regular interval.
                lastCheck = Date().addingTimeInterval(-Self.checkInterval + 8)
                if manual { issue = nil }
            } catch {
                Logger(subsystem: "dev.vibemonitoring.app", category: "recovery").error("Reconnect not confirmed")
                issue = "Automatic reconnect did not finish. Protection is still requested. Check Network Lock before continuing."
            }
        }
    }

    /// Fresh server addresses from the provider, only when they differ from the cached ones.
    private func refreshedServerAddresses() async -> [String]? {
        guard let manager = try? await loadManager(), [.connected, .reasserting].contains(manager.connection.status),
              let session = manager.connection as? NETunnelProviderSession,
              let saved = (manager.protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration?["bootstrapAddresses"] as? [String],
              let message = try? VPNProviderCommand.resolve.encoded(),
              let data = try? await Self.providerReply(session, message: message, timeout: VPNServerAddressRefresh.replyTimeout),
              let reply = try? JSONDecoder().decode(VPNServerAddresses.self, from: data),
              VPNServerAddressRefresh.shouldReplace(saved: saved, fresh: reply.addresses) else { return nil }
        return reply.addresses
    }

    /// Re-applies the same protected policy under a new revision so the filter reinstalls it and the provider's next
    /// renewal binds again. The mode stays protected throughout: nothing opens while this runs.
    func rebindLock(nodeID: String) {
        guard !demo, !busy, let current = networkLock.policy, current.mode == .protected, current.nodeID == nodeID,
              !networkLock.disabledOutsideApp else { return }
        busy = true
        lastLockRebind = Date()
        record(.init(time: Date(), kind: .reconnect, nodeID: nodeID, detail: "lock-rebind"))
        Logger(subsystem: "dev.vibemonitoring.app", category: "recovery").notice("Re-applying protected lock policy")
        Task {
            defer { busy = false }
            do {
                try await networkLock.apply(.init(mode: .protected, endpoints: current.endpoints, nodeID: nodeID,
                                                  directEgress: current.directEgress))
            } catch {
                Logger(subsystem: "dev.vibemonitoring.app", category: "recovery").error("Lock policy re-apply not confirmed")
            }
        }
    }

    var statusTitle: String {
        if reconnecting { return "Reconnecting VPN…" }
        if signed && !networkLock.didReadConfiguration && state == .off { return "Verifying saved network settings…" }
        if networkLock.disabledOutsideApp { return "Network lock disabled in macOS · direct traffic not blocked" }
        if networkLock.locked && !requested { return "Network locked · VPN paused" }
        if state == .unverified { return "Protection unverified · check VPN & Filters" }
        if (networkLock.wantsLock || networkLock.policy != nil) && !networkLock.confirmed { return "Network lock not confirmed" }
        if state == .blocked && networkLock.confirmed { return "Network locked · VPN not connected" }
        if state == .off { return "Direct access allowed" }
        if requested, !networkAvailable { return "No Internet on this Mac · VPN waits" }
        if state == .connected, lastHealth?.needsReconnect == true { return "VPN not passing traffic · recovering" }
        return state.title
    }

    private func refresh() async {
        guard !sleeping, !busy, !refreshing else { return }
        refreshing = true
        defer { refreshing = false; publishAccess() }
        let epoch = networkEpoch
        await networkLock.refresh()
        guard !busy, epoch == networkEpoch else { return }
        do {
            let profile = try await loadManager()
            guard !busy, epoch == networkEpoch else { return }
            let intent = networkLock.resume(requested: requested, profileEnabled: profile?.isEnabled == true)
            if intent == .paused || intent == .unverified {
                verifiedAt = nil
                state = intent == .paused ? .blocked : .unverified
                if intent == .paused {
                    // A crash between applying Pause and retiring the profile can leave an enabled manager.
                    requested = false
                    UserDefaults.standard.set(false, forKey: "vpnProtectionRequested")
                }
                traffic = nil; trafficSample = nil; providerDiagnostics = nil
                lastHealth = nil; lastHealthAt = nil; providerTimeouts = 0
                return
            }
            verifiedAt = Date()
            guard let manager = profile else {
                lastHealth = nil; lastHealthAt = nil; providerTimeouts = 0
                traffic = nil; trafficSample = nil; providerDiagnostics = nil
                state = networkLock.locked ? .blocked : (requested || networkLock.wantsLock ? .unverified : .off); return
            }
            guard !busy else { return }
            if intent == .protected && !requested {
                requested = true
                UserDefaults.standard.set(true, forKey: "vpnProtectionRequested")
            }
            let status = manager.connection.status
            var health: VPNProviderHealth?
            if status == .connected || status == .reasserting, let session = manager.connection as? NETunnelProviderSession {
                do {
                    let body = try await Self.providerReply(session)
                    guard !busy, epoch == networkEpoch else { return }
                    health = try JSONDecoder().decode(VPNProviderHealth.self, from: body)
                    providerTimeouts = 0
                } catch {
                    guard !busy, epoch == networkEpoch else { return }
                    // A hung provider must not keep feeding its last (possibly "no network") report.
                    providerTimeouts += 1
                    lastHealth = nil; lastHealthAt = nil
                    throw error
                }
            } else { providerTimeouts = 0 }
            providerDiagnostics = health?.diagnostics
            lastHealth = health
            lastHealthAt = health == nil ? nil : Date()
            guard manager.connection.status == status else {
                lastHealth = nil
                traffic = nil; trafficSample = nil; providerDiagnostics = nil
                state = requested ? .unverified : .off
                return
            }
            let system: String
            switch status {
            case .connected: system = "connected"
            case .connecting: system = "connecting"
            case .reasserting: system = "reasserting"
            default: system = "disconnected"
            }
            state = VPNProtectionState.evaluate(requested: requested, policyValid: policyValid(manager), system: system,
                                                 health: health, healthAge: health == nil ? nil : 0,
                                                 expectedNodeID: subscription?.selectedID)
            if networkLock.locked && !requested { state = .blocked }
            else if networkLock.wantsLock || requested || networkLock.policy != nil {
                if !networkLock.confirmed { state = .unverified }
                else if requested, status == .disconnected, networkLock.policy?.nodeID == subscription?.selectedID { state = .blocked }
                else if state == .connected,
                        networkLock.policy?.nodeID != subscription?.selectedID || health?.interfaceName == nil
                        || networkLock.health?.tunnelInterface != health?.interfaceName { state = .unverified }
            }
            if state == .connected, let name = health?.interfaceName, let sample = VPNTrafficSample.read(name) {
                traffic = VPNTrafficRate.between(trafficSample, sample)
                trafficSample = sample
            } else { traffic = nil; trafficSample = nil }
            if state == .connected && issue == VPNError.providerUnavailable.localizedDescription { issue = nil }
        } catch {
            guard !busy, epoch == networkEpoch else { return }
            verifiedAt = nil
            state = networkLock.locked ? .blocked : .unverified
            traffic = nil; trafficSample = nil; providerDiagnostics = nil
            if requested { issue = VPNError.providerUnavailable.localizedDescription }
        }
    }

    private func policyValid(_ manager: NETunnelProviderManager) -> Bool {
        guard manager.isEnabled, !manager.isOnDemandEnabled,
              let configuration = manager.protocolConfiguration as? NETunnelProviderProtocol,
              configuration.providerBundleIdentifier == VPNInstallation.providerID,
              configuration.includeAllNetworks, configuration.enforceRoutes, !configuration.excludeLocalNetworks,
              !configuration.disconnectOnSleep, configuration.passwordReference != nil,
              let addresses = configuration.providerConfiguration?["bootstrapAddresses"] as? [String],
              (try? VPNTunnelConfiguration.validatedAddresses(addresses)) != nil,
              (manager.onDemandRules ?? []).isEmpty else { return false }
        if #available(macOS 13.3, *), configuration.excludeAPNs || configuration.excludeCellularServices { return false }
        if #available(macOS 14.4, *), configuration.excludeDeviceCommunication { return false }
        return true
    }

    func loadManager() async throws -> NETunnelProviderManager? {
        let own = try await loadManagers()
        guard own.count <= 1 else { throw VPNError.invalidConfiguration }
        return own.first
    }

    private func loadManagers() async throws -> [NETunnelProviderManager] {
        let all: [NETunnelProviderManager] = try await withCheckedThrowingContinuation { continuation in
            NETunnelProviderManager.loadAllFromPreferences { values, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: values ?? []) }
            }
        }
        return all.filter { ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == VPNInstallation.providerID }
    }

    func save(_ manager: NETunnelProviderManager) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            manager.saveToPreferences { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }

    private func reload(_ manager: NETunnelProviderManager) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            manager.loadFromPreferences { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }

    static func providerReply(_ session: NETunnelProviderSession, message: Data = Data("status".utf8), timeout: Double = 2,
                              limit: Int = 4_096) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let reply = VPNReply(continuation)
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { reply.complete(.failure(VPNError.providerUnavailable)) }
            do {
                try session.sendProviderMessage(message) { data in
                    if let data, data.count <= limit { reply.complete(.success(data)) }
                    else { reply.complete(.failure(VPNError.providerUnavailable)) }
                }
            } catch { reply.complete(.failure(VPNError.providerUnavailable)) }
        }
    }

    nonisolated func request(_ request: OSSystemExtensionRequest, actionForReplacingExtension existing: OSSystemExtensionProperties,
                             withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction { .replace }

    nonisolated func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        Task { @MainActor in issue = "Approve VibeMonitoring's network extension in macOS Settings." }
    }

    nonisolated func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        Task { @MainActor in
            guard request === activation else { return }
            busy = false
            installed = result == .completed
            if installed { registeredBuild = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String }
            issue = installed ? nil : "Restart macOS to finish installing the network extension."
            activation = nil
        }
    }

    nonisolated func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        Task { @MainActor in
            if request === activation {
                busy = false
                issue = ComponentInstall.message("VPN", code: (error as NSError).code)
                activation = nil
            }
        }
    }

    nonisolated func request(_ request: OSSystemExtensionRequest, foundProperties properties: [OSSystemExtensionProperties]) {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        let enabled = properties.contains {
            $0.bundleIdentifier == VPNInstallation.providerID && $0.isEnabled
                && $0.bundleShortVersion == version && $0.bundleVersion == build
        }
        let current = properties.first { $0.bundleIdentifier == VPNInstallation.providerID && $0.isEnabled }?.bundleVersion
        Task { @MainActor in
            guard activation == nil else { return }
            registeredBuild = current
            installed = enabled
        }
    }
}

private final class VPNReply: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data, Error>?
    init(_ continuation: CheckedContinuation<Data, Error>) { self.continuation = continuation }
    func complete(_ result: Result<Data, Error>) {
        lock.lock()
        let next = continuation
        continuation = nil
        lock.unlock()
        next?.resume(with: result)
    }
}

enum ComponentInstall {
    static func message(_ name: String, code: Int) -> String {
        if code == OSSystemExtensionError.Code.codeSignatureInvalid.rawValue ||
            code == OSSystemExtensionError.Code.validationFailed.rawValue {
            return "macOS rejected \(name) (\(code)). Use a signed, Apple-notarized build in Applications. Retrying the same unverified build won’t fix it."
        }
        return "macOS could not install \(name) (\(code)). Check the approval in System Settings → Login Items & Extensions."
    }
}
