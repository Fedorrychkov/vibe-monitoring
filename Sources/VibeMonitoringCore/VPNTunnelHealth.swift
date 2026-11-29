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

    public init() {}

    public func allows(history: VPNHealthHistory, nodeID: String?, now: Date = Date()) -> Bool {
        let attempts = history.since(now.addingTimeInterval(-window)).filter { $0.kind == .reconnect && $0.nodeID == nodeID }
        if let last = attempts.last, now.timeIntervalSince(last.time) < cooldown { return false }
        return attempts.count < maximumAttempts
    }
}
