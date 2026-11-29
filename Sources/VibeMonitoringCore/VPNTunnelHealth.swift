import Foundation

/// End-to-end check from inside the provider: a plain HTTP request through a loopback-only, password-protected
/// HTTP inbound of the core, routed to the proxy outbound. Only a reply from the real target proves that packets
/// reach the server and come back; the core itself answers 503 when the server cannot be reached.
public struct VPNTunnelProbe: Equatable, Sendable {
    public static let target = VPNTunnelConfiguration.healthCheckHost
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

    public var request: Data {
        let credentials = Data("\(user):\(password)".utf8).base64EncodedString()
        return Data(("GET http://\(Self.target)/cdn-cgi/trace HTTP/1.1\r\nHost: \(Self.target)\r\n"
            + "Proxy-Authorization: Basic \(credentials)\r\nUser-Agent: VibeMonitoring\r\nConnection: close\r\n\r\n").utf8)
    }

    /// True only for a response that came from the target, not from the core's own error replies.
    public static func passed(_ response: Data) -> Bool {
        guard let text = String(data: response.prefix(4_096), encoding: .utf8) ?? String(data: response.prefix(4_096), encoding: .isoLatin1),
              let header = text.components(separatedBy: "\r\n\r\n").first else { return false }
        let lines = header.components(separatedBy: "\r\n")
        guard let status = lines.first, status.hasPrefix("HTTP/1."),
              let code = status.split(separator: " ").dropFirst().first.flatMap({ Int($0) }),
              (200..<500).contains(code), code != 407 else { return false }
        return lines.dropFirst().contains { $0.lowercased().hasPrefix("server:") && $0.lowercased().contains("cloudflare") }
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
