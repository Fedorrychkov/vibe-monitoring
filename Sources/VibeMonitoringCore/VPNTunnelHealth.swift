import Foundation

/// End-to-end check from inside the provider: an HTTPS request to the health-check host through a loopback-only,
/// password-protected HTTP inbound of the core that is routed to the proxy outbound. The request succeeds only when
/// the server relays a TLS session that validates for the target's certificate, so neither the core nor anything
/// on the path can fake a pass. Redirects are not followed; the body is not read.
public struct VPNTunnelProbe: Equatable, Sendable {
    public static let url = URL(string: VPNTunnelConfiguration.healthCheckURL)!
    public let port: Int
    public let user: String
    public let password: String

    public init(port: Int, user: String = Self.token(), password: String = Self.token()) throws {
        guard (1_024...65_535).contains(port),
              [user, password].allSatisfy({ $0.count >= 16 && $0.allSatisfy { $0.isLetter || $0.isNumber } }) else {
            throw VPNError.invalidConfiguration
        }
        self.port = port; self.user = user; self.password = password
    }

    public static func token() -> String {
        (0..<24).map { _ in String("abcdefghijklmnopqrstuvwxyz0123456789".randomElement()!) }.joined()
    }

    /// The core's inbound that the provider talks to. Loopback only; never reachable from the network.
    public var inbound: [String: Any] {
        ["tag": "vibe-probe", "listen": "127.0.0.1", "port": port, "protocol": "http",
         "settings": ["accounts": [["user": user, "pass": password]], "allowTransparent": false]]
    }

    /// Any HTTP status over a validated TLS session counts: the target answered.
    public static func passed(statusCode: Int?) -> Bool { statusCode.map { (200..<500).contains($0) } ?? false }

    /// Runs one probe; returns the response time in milliseconds, or nil when the target was not reached.
    public func run(timeout: TimeInterval = 8) async -> Int? {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [
            "HTTPSEnable": 1, "HTTPSProxy": "127.0.0.1", "HTTPSPort": port,
            "HTTPEnable": 1, "HTTPProxy": "127.0.0.1", "HTTPPort": port,
        ]
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.waitsForConnectivity = false
        let delegate = ProbeDelegate(user: user, password: password)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: Self.url)
        request.httpMethod = "HEAD"
        let started = Date()
        guard let (_, response) = try? await session.data(for: request),
              Self.passed(statusCode: (response as? HTTPURLResponse)?.statusCode) else { return nil }
        return Int(Date().timeIntervalSince(started) * 1_000)
    }
}

private final class ProbeDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let credential: URLCredential
    init(user: String, password: String) { credential = URLCredential(user: user, password: password, persistence: .none) }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        // Credentials go only to our loopback proxy, once; server trust uses the system's default validation.
        if challenge.protectionSpace.isProxy(), challenge.protectionSpace.host == "127.0.0.1", challenge.previousFailureCount == 0 {
            completionHandler(.useCredential, credential)
        } else if challenge.protectionSpace.isProxy() {
            completionHandler(.cancelAuthenticationChallenge, nil)
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Decides how the provider reacts to probe results. Pure, so the escalation can be tested without a tunnel.
///
/// One failed probe is retried quickly (sleep/wake and network changes cause single misses). Two failures in a row
/// restart the core in place; when restarts no longer help the provider asks the app for a full reconnect,
/// which is what recovers a tunnel whose interface or server path went stale. The network lock stays closed
/// throughout, so no step leaks traffic.
public struct VPNTunnelRecovery: Sendable {
    public enum Action: Equatable, Sendable { case none, retrySoon, restartCore, requestReconnect }

    public var maximumCoreRestarts = 2
    public private(set) var consecutiveFailures = 0
    public private(set) var restartsSincePass = 0
    public private(set) var needsReconnect = false

    public init() {}

    public mutating func record(passed: Bool, networkAvailable: Bool) -> Action {
        // Without a physical network nothing is the tunnel's fault; wait for the path to come back.
        guard networkAvailable else { consecutiveFailures = 0; return .none }
        if passed { self = Self(maximumCoreRestarts: maximumCoreRestarts); return .none }
        consecutiveFailures += 1
        if needsReconnect { return .requestReconnect }
        guard consecutiveFailures >= 2 else { return .retrySoon }
        guard restartsSincePass < maximumCoreRestarts else { needsReconnect = true; return .requestReconnect }
        restartsSincePass += 1
        consecutiveFailures = 0
        return .restartCore
    }

    /// Seconds until the next probe.
    public var nextProbeDelay: Double { consecutiveFailures > 0 || needsReconnect ? 5 : 20 }

    private init(maximumCoreRestarts: Int) { self.maximumCoreRestarts = maximumCoreRestarts }
}

/// The app's side of the escalation: when a full reconnect is allowed. Bounded so a dead server or a broken
/// network does not turn into a reconnect loop; after that, server failover or the user decides.
public struct VPNReconnectPolicy: Sendable {
    /// Status polls (every ~2 s, 2 s timeout) without a provider reply before the tunnel is treated as hung.
    public static let unresponsivePolls = 5
    public var cooldown: TimeInterval = 90
    public var maximumAttempts = 3
    public var window: TimeInterval = 30 * 60

    public static let lighterSteps: Set<String> = ["lock-rebind", "server-address-changed"]

    /// The single history entry for one recovery attempt, written once its outcome path is known: a server-address
    /// update is a lighter step, everything else is a real reconnect that counts against the budget.
    public static func event(reason: String, nodeID: String, addressChanged: Bool, time: Date = Date()) -> VPNHealthEvent {
        VPNHealthEvent(time: time, kind: .reconnect, nodeID: nodeID, detail: addressChanged ? "server-address-changed" : reason)
    }

    public init() {}

    public func allows(history: VPNHealthHistory, nodeID: String?, now: Date = Date()) -> Bool {
        // Lock rebinds and address updates are lighter steps with their own spacing; only real reconnects count.
        let attempts = history.since(now.addingTimeInterval(-window)).filter {
            $0.kind == .reconnect && $0.nodeID == nodeID && !Self.lighterSteps.contains($0.detail ?? "")
        }
        if let last = attempts.last, now.timeIntervalSince(last.time) < cooldown { return false }
        return attempts.count < maximumAttempts
    }
}

/// Re-resolves the server from inside the provider when cached bootstrap addresses may be stale. Ordinary DNS cannot
/// help then: app lookups go into the stalled tunnel and the lock blocks plain DNS. The provider queries Cloudflare's
/// DNS-over-HTTPS JSON API at the fixed resolver IPs the lock allows only while the tunnel is bound
/// (`NetworkLockPolicy.resolverEndpoints`). TLS is validated by the system; nothing is cached.
public enum VPNServerAddressRefresh {
    /// Hard upper bound for one refresh, including the fallback resolver. Callers wait at least `replyTimeout`.
    public static let deadline: TimeInterval = 10
    public static let replyTimeout: TimeInterval = deadline + 5
    static let requestTimeout: TimeInterval = 4

    public static func resolve(_ host: String) async -> [String]? {
        if (try? VPNTunnelConfiguration.validatedAddresses([host])) != nil { return [host] }
        guard validHost(host) else { return nil }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = requestTimeout
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let started = Date()
        for resolver in NetworkLockPolicy.resolverEndpoints.map(\.ip) {
            // A and AAAA in parallel: one resolver costs at most `requestTimeout`, both stay within `deadline`.
            guard Date().timeIntervalSince(started) + requestTimeout <= deadline else { break }
            async let v4 = query(session, resolver: resolver, host: host, type: "A")
            async let v6 = query(session, resolver: resolver, host: host, type: "AAAA")
            let answers = await [v4, v6].compactMap { $0 }
            guard !answers.isEmpty else { continue }
            let addresses = answers.flatMap { $0 }
            return addresses.isEmpty ? nil : (try? VPNTunnelConfiguration.validatedAddresses(Array(addresses.prefix(32))))
        }
        return nil
    }

    private static func query(_ session: URLSession, resolver: String, host: String, type: String) async -> [String]? {
        var components = URLComponents()
        components.scheme = "https"; components.host = resolver; components.path = "/dns-query"
        components.queryItems = [.init(name: "name", value: host), .init(name: "type", value: type)]
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: requestTimeout)
        request.setValue("application/dns-json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return parse(data)
    }

    /// A and AAAA answers from a DoH JSON reply; nil when the reply is not a successful DNS answer.
    public static func parse(_ data: Data) -> [String]? {
        guard data.count <= 64 * 1024,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["Status"] as? Int == 0 else { return nil }
        let answers = json["Answer"] as? [[String: Any]] ?? []
        return answers.compactMap { answer -> String? in
            guard let type = answer["type"] as? Int, type == 1 || type == 28, let value = answer["data"] as? String,
                  (try? VPNTunnelConfiguration.validatedAddresses([value])) != nil else { return nil }
            return value
        }
    }

    /// Replace the cached addresses only when none of them is still published. Round-robin DNS returns changing
    /// subsets of a pool; an overlap means the cache is not stale and a reconnect is the right fix.
    public static func shouldReplace(saved: [String], fresh: [String]?) -> Bool {
        guard let fresh, !fresh.isEmpty, (try? VPNTunnelConfiguration.validatedAddresses(fresh)) != nil else { return false }
        return Set(fresh).isDisjoint(with: saved)
    }

    /// At most one address update per server in this period.
    public static let spacing: TimeInterval = 5 * 60

    public static func allowed(history: VPNHealthHistory, nodeID: String, now: Date = Date()) -> Bool {
        !history.since(now.addingTimeInterval(-spacing)).contains {
            $0.kind == .reconnect && $0.nodeID == nodeID && $0.detail == "server-address-changed"
        }
    }

    static func validHost(_ host: String) -> Bool {
        guard !host.isEmpty, host.utf8.count <= 253 else { return false }
        return host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
            (1...63).contains(label.count) && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
                && label.first != "-" && label.last != "-"
        }
    }
}

/// The app's next recovery step for a tunnel the network lock does not confirm. Rebinding re-applies the same protected
/// policy under a new revision (the lock never opens); if that does not help, the tunnel is reconnected.
public enum VPNLockRecovery {
    public enum Step: Equatable, Sendable { case wait, rebind, reconnect }
    public static let grace: TimeInterval = 15
    public static let rebindSpacing: TimeInterval = 120

    public static func step(unconfirmedSince: Date?, lastRebind: Date?, now: Date = Date()) -> Step {
        guard let unconfirmedSince, now.timeIntervalSince(unconfirmedSince) >= grace else { return .wait }
        if let lastRebind, now.timeIntervalSince(lastRebind) < rebindSpacing {
            // A rebind ran recently; give it the grace period, then escalate.
            return now.timeIntervalSince(lastRebind) >= grace ? .reconnect : .wait
        }
        return .rebind
    }
}
