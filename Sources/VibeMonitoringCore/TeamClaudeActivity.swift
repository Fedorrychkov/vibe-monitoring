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
}

public struct TeamClaudePolling {
    public enum Check { case full, activity }
    private var lastFull: Date?
    private var lastAttempt: Date?
    private var retryAfter: Date?
    private var lastManual: Date?
    private var delay: TimeInterval = 60

    public init() {}

    public mutating func begin(live: Bool, force: Bool = false, manual: Bool = false, now: Date = Date()) -> Check? {
        let since = now.timeIntervalSince(lastAttempt ?? .distantPast)
        // Directory relists can be automatic. Only the explicit pool button bypasses backoff.
        if manual {
            guard now.timeIntervalSince(lastManual ?? .distantPast) >= 2 else { return nil }
            lastManual = now
        } else {
            guard since >= (force ? 2 : 10), now >= (retryAfter ?? .distantPast) else { return nil }
        }
        if manual || force || retryAfter != nil || now.timeIntervalSince(lastFull ?? .distantPast) >= 60 {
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
