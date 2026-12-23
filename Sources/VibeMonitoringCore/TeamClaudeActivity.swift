import Foundation

/// The service exposes recent events for the shared pool, without request or session IDs.
public struct TeamClaudeActivity: Decodable, Sendable {
    public struct Event: Decodable, Sendable {
        public let model: String
        public let name: String
        public let at: Date
    }

    public let rotation: Int?
    public let events: [Event]

    public func recent(at now: Date = Date()) -> [Event] {
        events.filter { (-2...600).contains(now.timeIntervalSince($0.at)) }.sorted { $0.at > $1.at }
    }

    public func candidates(for session: CodexSession, at now: Date = Date()) -> [String] {
        guard session.agent == .claude, session.claudeRoute == .team, session.displayPhase(at: now) == .running,
              let model = session.model, let last = session.lastActivity else { return [] }
        let matches = recent(at: now).filter {
            $0.model == model && now.timeIntervalSince($0.at) <= 30 && abs($0.at.timeIntervalSince(last)) <= 12
                && $0.at >= (session.stateChangedAt ?? .distantPast).addingTimeInterval(-2)
        }
        return Set(matches.map(\.name)).sorted()
    }
}

public struct TeamClaudePolling {
    public enum Check { case full, activity }
    private var lastFull: Date?
    private var lastAttempt: Date?
    private var retryAfter: Date?
    private var delay: TimeInterval = 60

    public init() {}

    public mutating func begin(live: Bool, force: Bool = false, now: Date = Date()) -> Check? {
        let since = now.timeIntervalSince(lastAttempt ?? .distantPast)
        guard since >= (force ? 2 : 10), now >= (retryAfter ?? .distantPast) else { return nil }
        if force || retryAfter != nil || now.timeIntervalSince(lastFull ?? .distantPast) >= 60 {
            lastFull = now
            lastAttempt = now
            return .full
        }
        guard live else { return nil }
        lastAttempt = now
        return .activity
    }

    public mutating func finish(success: Bool, now: Date = Date()) {
        retryAfter = success ? nil : now.addingTimeInterval(delay)
        delay = success ? 60 : min(300, delay * 2)
    }
}
