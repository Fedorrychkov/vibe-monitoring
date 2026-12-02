import Darwin
import Foundation
import NetworkExtension
import os
import VibeMonitoringCore
import VibeXray

@objc(VibePacketTunnelProvider)
final class PacketTunnelProvider: NEPacketTunnelProvider, @unchecked Sendable {
    private let work = DispatchQueue(label: "dev.vibemonitoring.tunnel-core")
    private var node: VPNNode?
    private var resolvedAddresses: [String] = []
    private var stopping = false
    private var running = false
    private var issue: String?
    private var interfaceName: String?
    private var packets: VPNPacketBridge?
    private var watchdog: DispatchSourceTimer?
    private var previousPath: NWPath?
    private var diagnostics = VPNProviderDiagnostics()
    private var pathObservation: NSKeyValueObservation?
    private var bindingInFlight = false
    private var retryDelay: Double = 1
    private var retryAt: Double = 0
    private var routing = VPNRoutingUpdate(rules: VPNRoutingRules(), observeTraffic: false)
    private var trafficLogPath: String?
    private var trafficLogWriter: Int32?
    private let traffic = TrafficRecorder()
    // End-to-end health: probes through the server, escalation, and calmer reactions to sleep and path changes.
    private var probe: VPNTunnelProbe?
    private var recovery = VPNTunnelRecovery()
    private var probing = false
    private var nextProbeAt: Double = 0
    private var pathRestartAt: Double?
    private var lockBound: Bool?
    private var lastProbePassed: Bool?
    private var lastProbeMilliseconds: Int?
    private let healthLog = Logger(subsystem: "dev.vibemonitoring.app.tunnel", category: "health")

    private static func uptime() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000 }

    override func startTunnel(options: [String: NSObject]?, completionHandler: @escaping (Error?) -> Void) {
        Logger(subsystem: "dev.vibemonitoring.app.tunnel", category: "lifecycle").notice("Tunnel start requested")
        lockBound = nil
        work.async { [self] in
            var stage = "configuration"
            do {
                self.stopping = false
                self.running = false
                self.watchdog?.cancel()
                self.pathObservation = nil
                self.recovery = VPNTunnelRecovery()
                _ = try? XrayCore.invoke("stopXray")
                guard let configuration = self.protocolConfiguration as? NETunnelProviderProtocol,
                      configuration.includeAllNetworks, configuration.enforceRoutes, !configuration.excludeLocalNetworks,
                      let reference = configuration.passwordReference else { throw VPNError.invalidConfiguration }
                stage = "credential-read"
                let node = try VPNKeychain.loadSelected(reference: reference)
                guard configuration.providerConfiguration?["nodeID"] as? String == node.id else { throw VPNError.invalidConfiguration }
                self.node = node
                // Invalid routing data falls back to the full tunnel: never more direct traffic than intended.
                self.routing = (configuration.providerConfiguration?["routing"] as? Data)
                    .flatMap { try? VPNRoutingUpdate.decode($0) } ?? VPNRoutingUpdate(rules: VPNRoutingRules(), observeTraffic: false)
                stage = "bootstrap-addresses"
                guard let saved = configuration.providerConfiguration?["bootstrapAddresses"] as? [String] else {
                    throw VPNError.invalidConfiguration
                }
                let addresses = try VPNTunnelConfiguration.validatedAddresses(saved)
                self.resolvedAddresses = addresses
                let settings = try VPNTunnelConfiguration.networkSettings(remoteAddress: addresses[0])
                self.setTunnelNetworkSettings(settings) { error in
                    self.work.async {
                        if let error {
                            self.failStartup(stage: "network-settings", error: error, completionHandler: completionHandler)
                            return
                        }
                        do {
                            guard !self.stopping else { throw VPNError.providerUnavailable }
                            self.interfaceName = try self.tunnelInterface()
                            let flow = self.packetFlow
                            self.packets = try VPNPacketBridge(read: { flow.readPackets(completionHandler: $0) },
                                                               write: { flow.writePackets($0, withProtocols: $1) })
                            self.packets?.start()
                            try self.startCore(node, addresses: addresses)
                            self.installWatchdog()
                            self.previousPath = self.defaultPath
                            self.pathObservation = self.observe(\.defaultPath, options: [.new]) { [weak self] _, _ in
                                self?.work.async { [weak self] in self?.pathChanged() }
                            }
                            completionHandler(nil)
                            Logger(subsystem: "dev.vibemonitoring.app.tunnel", category: "lifecycle").notice("Tunnel start completed")
                        } catch {
                            self.failStartup(stage: "core-startup", error: error, completionHandler: completionHandler)
                        }
                    }
                }
            } catch { self.failStartup(stage: stage, error: error, completionHandler: completionHandler) }
        }
    }

    private func failStartup(stage: String, error: Error, completionHandler: (Error?) -> Void) {
        // Fixed stages and numeric codes only; never log the selected node or configuration.
        let code = (error as? VPNCredentialFailure)?.status ?? Int32(clamping: (error as NSError).code)
        Logger(subsystem: "dev.vibemonitoring.app.tunnel", category: "startup")
            .error("Tunnel startup failed at \(stage, privacy: .public); code \(code, privacy: .public)")
        _ = try? XrayCore.invoke("stopXray")
        packets?.stop(); packets = nil
        running = false
        completionHandler(VPNError.invalidConfiguration)
    }

    private func startCore(_ node: VPNNode, addresses: [String]) throws {
        // Xray reads only our local socket; NEPacketTunnelFlow owns the system's packet channel.
        guard let packets else { throw VPNError.providerUnavailable }
        let fd = packets.descriptor
        let observing = routing.observes
        if !observing { closeTrafficLog() }
        traffic.setObserving(observing)
        let probe = Self.loopbackPort().flatMap { try? VPNTunnelProbe(port: $0) }
        let config = try VPNTunnelConfiguration.build(node: node, descriptor: fd, addresses: addresses, routing: routing.rules,
                                                      trafficLog: observing ? openTrafficLog() : nil, probe: probe)
        guard let json = String(data: config, encoding: .utf8) else { throw VPNError.invalidConfiguration }
        _ = try XrayCore.invoke("runXray", payload: ["xrayJson": json])
        guard try XrayCore.invoke("getXrayState")["running"] as? Bool == true else { throw VPNError.providerUnavailable }
        running = true
        diagnostics.coreStarts += 1
        issue = nil
        retryDelay = 1
        reasserting = false
        self.probe = probe
        probing = false
        lastProbePassed = nil
        lastProbeMilliseconds = nil
        nextProbeAt = Self.uptime() + 3
        healthLog.notice("Core started; restart reason \(self.diagnostics.lastRestart?.rawValue ?? "start", privacy: .public); probe \(probe == nil ? "unavailable" : "ready", privacy: .public)")
        bindNetworkLock()
    }

    /// A free loopback port for the probe inbound. The core binds it moments later; a lost race only skips probes.
    private static func loopbackPort() -> Int? {
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard socket >= 0 else { return nil }
        defer { close(socket) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socket, $0, length) == 0 && getsockname(socket, $0, &length) == 0 }
        }
        guard bound else { return nil }
        let port = Int(UInt16(bigEndian: address.sin_port))
        return port >= 1_024 ? port : nil
    }

    private func runProbe() {
        guard let probe, !probing, running, !reasserting, !stopping else { return }
        probing = true
        let generation = diagnostics.coreStarts
        Task { [weak self] in
            let milliseconds = await probe.run(timeout: 8)
            self?.work.async { self?.finishProbe(milliseconds: milliseconds, generation: generation) }
        }
    }

    private func finishProbe(milliseconds: Int?, generation: Int) {
        probing = false
        let passed = milliseconds != nil
        guard !stopping else { return }
        // A restart during the probe makes its result meaningless for the new core.
        guard generation == diagnostics.coreStarts, running, !reasserting else { nextProbeAt = Self.uptime() + 3; return }
        let network = defaultPath?.status == .satisfied
        lastProbePassed = passed
        lastProbeMilliseconds = milliseconds
        if let counts = packets?.counters() {
            healthLog.notice("Packet path; server probe \(passed ? "passed" : "failed", privacy: .public); system-to-core \(counts.toCore, privacy: .public)/\(counts.fromSystem, privacy: .public); core-to-system \(counts.toSystem, privacy: .public)/\(counts.fromCore, privacy: .public); dropped \(counts.dropped, privacy: .public)")
        }
        if passed { diagnostics.probesPassed = (diagnostics.probesPassed ?? 0) + 1 }
        else { diagnostics.probesFailed = (diagnostics.probesFailed ?? 0) + 1 }
        let wasStuck = recovery.needsReconnect
        let action = recovery.record(passed: passed, networkAvailable: network)
        nextProbeAt = Self.uptime() + recovery.nextProbeDelay
        if passed && wasStuck { healthLog.notice("Probe passed again; recovered") }
        switch action {
        case .none: break
        case .retrySoon:
            healthLog.notice("Probe failed; retrying before acting (network \(network ? "up" : "down", privacy: .public))")
        case .restartCore:
            healthLog.error("Probes failed twice; restarting core in place (\(self.recovery.restartsSincePass, privacy: .public))")
            requestRestart(reason: .probeFailed)
        case .requestReconnect:
            if !wasStuck { healthLog.error("Core restarts did not restore traffic; asking the app to reconnect the tunnel") }
        }
    }

    private func bindNetworkLock() {
        guard !bindingInFlight, !stopping, let node, let interfaceName,
              let binding = try? NetworkLockClient.binding(nodeID: node.id, interface: interfaceName) else { return }
        bindingInFlight = true
        Task {
            let health = try? await NetworkLockClient.status(binding: binding)
            work.async { [self] in
                bindingInFlight = false
                guard self.node?.id == binding.nodeID, !stopping else { return }
                let bound = health?.active == true && health?.tunnelInterface == binding.interface
                if !bound {
                    issue = "network-lock-unconfirmed"
                    diagnostics.lockRejections = (diagnostics.lockRejections ?? 0) + 1
                } else if issue == "network-lock-unconfirmed" { issue = nil }
                if bound != lockBound {
                    // Without a renewed binding the filter drops this tunnel's packets; make that visible.
                    if bound { self.healthLog.notice("Network lock binding renewed") }
                    else { self.healthLog.error("Network lock refused or did not answer the binding renewal (\(health == nil ? "no reply" : "mismatch", privacy: .public))") }
                    lockBound = bound
                }
            }
        }
    }

    private func installWatchdog() {
        let timer = DispatchSource.makeTimerSource(queue: work)
        timer.schedule(deadline: .now() + 2, repeating: 2)
        timer.setEventHandler { [weak self] in
            guard let self, !self.stopping else { return }
            let alive = (try? XrayCore.invoke("getXrayState")["running"] as? Bool) == true
            if !alive || self.reasserting {
                if !alive && !self.reasserting { self.diagnostics.lastRestart = .coreStopped }
                self.recoverIfDue()
            }
            if self.running { self.bindNetworkLock() }
            let now = Self.uptime()
            if let at = self.pathRestartAt, now >= at {
                self.pathRestartAt = nil
                if self.defaultPath?.status == .satisfied { self.requestRestart(reason: .pathChanged) }
            }
            if now >= self.nextProbeAt { self.runProbe() }
        }
        watchdog = timer
        timer.resume()
    }

    private func pathChanged() {
        let path = defaultPath
        if let path, let previousPath, previousPath.isEqual(to: path) { return }
        if path == nil && previousPath == nil { return }
        previousPath = path
        diagnostics.pathChanges += 1
        // Paths flap during wake and roaming. Wait until the network settles and is usable, then restart once.
        guard path?.status == .satisfied else {
            pathRestartAt = nil
            healthLog.notice("Physical network unavailable; waiting")
            return
        }
        pathRestartAt = Self.uptime() + 2
    }

    private func requestRestart(reason: VPNProviderDiagnostics.RestartReason) {
        guard !stopping else { return }
        healthLog.notice("Restarting core; reason \(reason.rawValue, privacy: .public)")
        if reason == .pathChanged { pathRestartAt = nil }
        diagnostics.lastRestart = reason
        running = false
        reasserting = true
        issue = "network-reconnecting"
        retryAt = 0
        recoverIfDue()
    }

    private func recoverIfDue() {
        guard !stopping, let node else { return }
        running = false
        reasserting = true
        issue = "core-restarting"
        let now = Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000
        guard now >= retryAt else { return }
        do {
            _ = try? XrayCore.invoke("stopXray")
            // Reuse bootstrap DNS while reasserting; resolving through the stopped tunnel can deadlock recovery.
            try startCore(node, addresses: resolvedAddresses)
        } catch {
            issue = "core-restart-failed"
            retryAt = now + retryDelay
            retryDelay = min(30, retryDelay * 2)
            // Keep the provider reasserting; never disable the VPN policy after a core failure.
        }
    }

    override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        Logger(subsystem: "dev.vibemonitoring.app.tunnel", category: "lifecycle")
            .notice("Tunnel stop requested; reason \(reason.rawValue, privacy: .public)")
        work.async {
            self.stopping = true
            self.watchdog?.cancel()
            self.watchdog = nil
            self.pathObservation = nil
            _ = try? XrayCore.invoke("stopXray")
            self.running = false
            self.packets?.stop(); self.packets = nil
            self.interfaceName = nil
            self.traffic.setObserving(false)
            self.closeTrafficLog()
            completionHandler()
        }
    }

    /// Dark wakes call this many times a night. Check the path end to end instead of rebuilding the core each time;
    /// a failed probe escalates through `recovery`, and a real network change arrives as a path update.
    override func wake() {
        work.async {
            guard !self.stopping else { return }
            self.diagnostics.wakes = (self.diagnostics.wakes ?? 0) + 1
            self.nextProbeAt = min(self.nextProbeAt, Self.uptime() + 2)
            if !self.running || self.reasserting { self.requestRestart(reason: .wake) }
        }
    }

    override func handleAppMessage(_ messageData: Data, completionHandler: ((Data?) -> Void)?) {
        work.async {
            if let command = VPNProviderCommand.decode(messageData) {
                if command.resolveServer == true {
                    guard let host = self.node?.host, !self.stopping else { completionHandler?(nil); return }
                    // Off the core queue: the lookup can take seconds and status polls must keep answering.
                    Task {
                        let addresses = await VPNServerAddressRefresh.resolve(host)
                        Logger(subsystem: "dev.vibemonitoring.app.tunnel", category: "health")
                            .notice("Server re-resolution \(addresses == nil ? "failed" : "answered", privacy: .public)")
                        completionHandler?(addresses.flatMap { try? JSONEncoder().encode(VPNServerAddresses(addresses: $0)) })
                    }
                    return
                }
                if let cursor = command.trafficAfter {
                    completionHandler?(try? JSONEncoder().encode(self.traffic.reply(after: cursor)))
                    return
                }
                if let update = command.routing, !self.stopping {
                    self.routing = update
                    if !update.observes { self.traffic.setObserving(false) }
                    // Same in-place core replacement as a server switch; the interface and policy stay installed.
                    self.reasserting = true
                    self.running = false
                    self.issue = "routing-update"
                    self.diagnostics.lastRestart = .routingChange
                    self.retryAt = 0
                    self.recoverIfDue()
                }
            } else if messageData != Data("status".utf8) {
                do {
                    let change = try VPNServerChange.decode(messageData)
                    let node = try VPNKeychain.loadSelected(reference: change.reference)
                    guard !self.stopping, node.id == change.nodeID else { throw VPNError.invalidConfiguration }
                    // Keep the interface and full-tunnel policy installed throughout the core replacement.
                    self.reasserting = true
                    self.running = false
                    self.issue = "server-switching"
                    self.diagnostics.lastRestart = .serverSwitch
                    self.node = node
                    self.recovery = VPNTunnelRecovery()
                    self.resolvedAddresses = change.addresses
                    self.retryAt = 0
                    self.recoverIfDue()
                } catch { completionHandler?(nil); return }
            }
            var health = VPNProviderHealth(nodeID: self.node?.id ?? "", running: self.running,
                                           reasserting: self.reasserting, issue: self.issue)
            health.interfaceName = self.interfaceName
            var diagnostics = self.diagnostics
            diagnostics.packetFlow = self.packets?.counters()
            health.diagnostics = diagnostics
            health.routingFingerprint = self.routing.fingerprint
            health.physicalNetwork = self.defaultPath.map { $0.status == .satisfied }
            health.lastProbePassed = self.lastProbePassed
            health.lastProbeMilliseconds = self.lastProbeMilliseconds
            health.needsReconnect = self.recovery.needsReconnect
            completionHandler?(try? JSONEncoder().encode(health))
        }
    }

    /// A FIFO, not a file: site names reach only this process's memory and are never stored.
    private func openTrafficLog() -> String? {
        if let trafficLogPath { return trafficLogPath }
        let path = (NSTemporaryDirectory() as NSString).appendingPathComponent("vibe-traffic-\(getpid()).fifo")
        unlink(path)
        guard mkfifo(path, 0o600) == 0 else { return nil }
        let reader = open(path, O_RDONLY | O_NONBLOCK)
        guard reader >= 0 else { unlink(path); return nil }
        // Our own idle writer keeps reads blocking between core restarts instead of returning end-of-file.
        let writer = open(path, O_WRONLY | O_NONBLOCK)
        guard writer >= 0 else { close(reader); unlink(path); return nil }
        _ = fcntl(reader, F_SETFL, fcntl(reader, F_GETFL) & ~O_NONBLOCK)
        let recorder = traffic
        let thread = Thread {
            defer { close(reader) }
            var pending = Data()
            var chunk = [UInt8](repeating: 0, count: 16_384)
            while true {
                let count = read(reader, &chunk, chunk.count)
                if count == 0 { break }
                if count < 0 { if errno == EINTR { continue }; break }
                pending.append(contentsOf: chunk[0..<count])
                while let newline = pending.firstIndex(of: 10) {
                    let line = String(decoding: pending[pending.startIndex..<newline], as: UTF8.self)
                    pending.removeSubrange(pending.startIndex...newline)
                    if let parsed = VPNTrafficLog.parse(Substring(line)) { recorder.record(parsed.domain, parsed.route) }
                }
                if pending.count > 65_536 { pending.removeAll() }
            }
        }
        thread.name = "dev.vibemonitoring.tunnel-traffic"
        thread.start()
        trafficLogPath = path
        trafficLogWriter = writer
        return path
    }

    private func closeTrafficLog() {
        if let writer = trafficLogWriter { close(writer); trafficLogWriter = nil }
        if let path = trafficLogPath { unlink(path); trafficLogPath = nil }
    }

    deinit {
        if let writer = trafficLogWriter { close(writer) }
        if let path = trafficLogPath { unlink(path) }
    }

    private func tunnelInterface() throws -> String {
        // Socket metadata is used only to identify the interface for the lock, never to read/write packets.
        var names = Set<String>()
        for fd: Int32 in 0..<min(getdtablesize(), 4_096) {
            var name = [CChar](repeating: 0, count: Int(IFNAMSIZ))
            var length = socklen_t(name.count)
            if getsockopt(fd, SYSPROTO_CONTROL, 2, &name, &length) == 0,
               String(cString: name).hasPrefix("utun") { names.insert(String(cString: name)) }
        }
        guard names.count == 1, let name = names.first else { throw VPNError.providerUnavailable }
        return name
    }
}

/// Shared between the FIFO reader thread and the provider queue.
private final class TrafficRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = VPNTrafficBuffer()
    private var observing = false

    func setObserving(_ value: Bool) {
        lock.lock(); defer { lock.unlock() }
        observing = value
        if !value { buffer.clear() }
    }

    func record(_ domain: String, _ route: VPNRoute) {
        lock.lock(); defer { lock.unlock() }
        if observing { buffer.record(domain: domain, route: route) }
    }

    func reply(after cursor: Int) -> VPNTrafficReply {
        lock.lock(); defer { lock.unlock() }
        return buffer.reply(after: cursor, limit: 1_000)
    }
}

