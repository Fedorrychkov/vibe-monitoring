import Foundation

/// One entry in the connection history. Contains server IDs and names only, never visited domains.
public struct VPNHealthEvent: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        /// Periodic check through the tunnel succeeded or failed.
        case checkPassed, checkFailed
        /// The tunnel reported a problem or restarted its core.
        case tunnelIssue, tunnelRestart
        /// The Mac lost or changed its network; not the server's fault.
        case networkLost, networkChanged
        case manualSwitch, autoSwitch
        case switchConfirmed, switchFailed
        /// The app restarted the whole tunnel because in-place recovery did not help.
        case reconnect
    }

    public var id: UUID
    public var time: Date
    public var kind: Kind
    public var nodeID: String?
    public var milliseconds: Int?
    /// Short fixed reason: "Timeout", "core-restarting", the new server's name for switches.
    public var detail: String?

    public init(id: UUID = UUID(), time: Date, kind: Kind, nodeID: String? = nil, milliseconds: Int? = nil, detail: String? = nil) {
        self.id = id; self.time = time; self.kind = kind; self.nodeID = nodeID; self.milliseconds = milliseconds; self.detail = detail
    }

    public var isFailure: Bool { kind == .checkFailed || kind == .tunnelIssue || kind == .tunnelRestart || kind == .switchFailed }
}

/// Bounded history kept by the app (in memory and in a small local file).
public struct VPNHealthHistory: Codable, Equatable, Sendable {
    public static let retention: TimeInterval = 7 * 24 * 3600
    public static let maximumEvents = 5_000

    public private(set) var events: [VPNHealthEvent] = []

    public init(events: [VPNHealthEvent] = []) { self.events = events.sorted { $0.time < $1.time } }

    public mutating func append(_ event: VPNHealthEvent, now: Date = Date()) {
        events.append(event)
        if events.count > 1, events[events.count - 2].time > event.time { events.sort { $0.time < $1.time } }
        let cutoff = now.addingTimeInterval(-Self.retention)
        let first = events.firstIndex(where: { $0.time >= cutoff }) ?? events.endIndex
        if first > 0 { events.removeFirst(first) }
        if events.count > Self.maximumEvents { events.removeFirst(events.count - Self.maximumEvents) }
    }

    public func since(_ date: Date) -> ArraySlice<VPNHealthEvent> {
        let start = events.firstIndex { $0.time >= date } ?? events.endIndex
        return events[start...]
    }

    public static func decode(_ data: Data) throws -> Self {
        guard data.count <= 4 * 1024 * 1024 else { throw VPNError.invalidConfiguration }
        return Self(events: try JSONDecoder().decode(Self.self, from: data).events.suffix(maximumEvents).map { $0 })
    }
}

public struct VPNStability: Equatable, Sendable {
    public enum Level: Int, Comparable, Sendable {
        case unknown, stable, unstable, failing, offline
        public static func < (lhs: Level, rhs: Level) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    public var level: Level
    public var nodeID: String?
    /// Checks in the assessment window for the current server.
    public var checks: Int
    public var failures: Int
    public var consecutiveFailures: Int
    public var medianMilliseconds: Int?
    public var summary: String

    /// Looks at the current server's last few minutes. Network loss is reported as offline, not as a server fault.
    public static func assess(_ history: VPNHealthHistory, nodeID: String?, now: Date = Date(),
                              window: TimeInterval = 5 * 60, networkAvailable: Bool = true) -> VPNStability {
        guard networkAvailable else {
            return VPNStability(level: .offline, nodeID: nodeID, checks: 0, failures: 0, consecutiveFailures: 0,
                                medianMilliseconds: nil, summary: "No network on this Mac. The VPN server is not the cause.")
        }
        let recent = history.since(now.addingTimeInterval(-window)).filter { $0.nodeID == nodeID || $0.nodeID == nil }
        // A switch starts a fresh assessment for the new server.
        let relevant = recent.lastIndex { $0.kind == .manualSwitch || $0.kind == .autoSwitch || $0.kind == .switchConfirmed }.map { Array(recent[($0 + 1)...]) } ?? recent
        let checks = relevant.filter { $0.kind == .checkPassed || $0.kind == .checkFailed }
        let failures = relevant.filter(\.isFailure).count
        var consecutive = 0
        for event in checks.reversed() { if event.kind == .checkFailed { consecutive += 1 } else { break } }
        let latencies = checks.filter { $0.kind == .checkPassed }.compactMap(\.milliseconds).sorted()
        let median = latencies.isEmpty ? nil : latencies[latencies.count / 2]
        let level: Level
        let summary: String
        if checks.isEmpty && failures == 0 {
            level = .unknown; summary = "Not enough checks yet."
        } else if consecutive >= 3 {
            level = .failing; summary = "The last \(consecutive) checks through this server failed."
        } else if failures >= 3 || (checks.count >= 4 && Double(failures) / Double(checks.count) >= 0.25) {
            level = .unstable; summary = "\(failures) problem\(failures == 1 ? "" : "s") in the last \(Int(window / 60)) minutes."
        } else if let median, median > 1_500 {
            level = .unstable; summary = "Responses are slow (median \(median) ms)."
        } else {
            level = .stable; summary = median.map { "Stable, median \($0) ms." } ?? "Stable."
        }
        return VPNStability(level: level, nodeID: nodeID, checks: checks.count, failures: failures,
                            consecutiveFailures: consecutive, medianMilliseconds: median, summary: summary)
    }
}

/// What the app should do about the current stability.
public enum VPNFailoverAction: Equatable, Sendable {
    case none
    /// Tell the user the network is unstable (once per episode).
    case warn(String)
    /// Offer a better server; auto-switch is off or not allowed right now.
    case suggest(nodeID: String, reason: String)
    case switchTo(nodeID: String, reason: String)
}

public struct VPNFailoverPolicy: Sendable {
    public var autoSwitch: Bool
    /// Minimum time between automatic switches.
    public var cooldown: TimeInterval = 5 * 60
    /// At most this many automatic switches per `burstWindow`; then the app only suggests.
    public var maximumSwitches = 3
    public var burstWindow: TimeInterval = 30 * 60
    /// A server that failed recently is not offered again for this long.
    public var penalty: TimeInterval = 15 * 60

    public init(autoSwitch: Bool) { self.autoSwitch = autoSwitch }

    /// `candidates` are eligible backups in the selected group.
    public func decide(stability: VPNStability, history: VPNHealthHistory, candidates: [String],
                       now: Date = Date(), lastWarning: Date? = nil) -> VPNFailoverAction {
        switch stability.level {
        case .unknown, .stable, .offline:
            return .none
        case .unstable:
            if let lastWarning, now.timeIntervalSince(lastWarning) < 15 * 60 { return .none }
            return .warn(stability.summary)
        case .failing:
            guard let next = bestCandidate(candidates, current: stability.nodeID, history: history, now: now) else {
                if let lastWarning, now.timeIntervalSince(lastWarning) < 15 * 60 { return .none }
                return .warn(stability.summary + " No eligible backup passed a recent check in this group.")
            }
            let switches = history.since(now.addingTimeInterval(-burstWindow)).filter { $0.kind == .autoSwitch }
            let cooling = switches.last.map { now.timeIntervalSince($0.time) < cooldown } ?? false
            if autoSwitch && !cooling && switches.count < maximumSwitches {
                return .switchTo(nodeID: next, reason: stability.summary)
            }
            let why = autoSwitch ? " Automatic switching paused after \(switches.count) recent switch\(switches.count == 1 ? "" : "es")." : ""
            return .suggest(nodeID: next, reason: stability.summary + why)
        }
    }

    /// Prefers servers that worked recently and fast; skips ones that failed within the penalty period.
    func bestCandidate(_ candidates: [String], current: String?, history: VPNHealthHistory, now: Date) -> String? {
        let recent = history.since(now.addingTimeInterval(-penalty))
        let failed = Set(recent.filter(\.isFailure).compactMap(\.nodeID))
        let healthy = Set(recent.filter { $0.kind == .checkPassed && $0.milliseconds != nil }.compactMap(\.nodeID))
        let options = candidates.filter { $0 != current && !failed.contains($0) && healthy.contains($0) }
        let latency: (String) -> Int = { node in
            recent.last { $0.nodeID == node && $0.kind == .checkPassed }?.milliseconds ?? Int.max
        }
        return options.enumerated().min { lhs, rhs in
            (latency(lhs.element), lhs.offset) < (latency(rhs.element), rhs.offset)
        }?.element
    }
}
