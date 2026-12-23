import Foundation

/// Only a time interval is retained. Never reconstruct activity from before startup.
public struct AbsenceTracker: Sendable {
    public static let minimum: TimeInterval = 5 * 60
    public static let lifetime: TimeInterval = 30 * 60
    private var lastInput: Date?
    private var lastPoll: Date?
    private var sleepingSince: Date?

    public init() {}

    public mutating func willSleep(at now: Date) {
        sleepingSince = lastInput ?? now
    }

    /// The HID idle clock may pause or reset during sleep. Use the actual sleep boundary.
    public mutating func didWake(at now: Date) -> DateInterval? {
        guard let start = sleepingSince else { return nil }
        sleepingSince = nil
        lastPoll = now
        lastInput = now
        return interval(start: start, end: now)
    }

    public mutating func sample(idle: TimeInterval, at now: Date) -> DateInterval? {
        guard sleepingSince == nil else { return nil }
        guard idle.isFinite, idle >= 0, idle < 10 * 365 * 86_400,
              lastPoll.map({ $0 <= now }) ?? true else {
            self = Self()
            return nil
        }
        defer { lastPoll = now }
        guard let lastInput, let lastPoll else {
            lastInput = now
            return nil
        }
        let input = now.addingTimeInterval(-idle)
        // The idle clock is sampled just after wall time. Jitter is not new activity.
        guard input > lastInput, input > lastPoll.addingTimeInterval(-0.1) else { return nil }
        self.lastInput = input
        // A suspended scanner alone isn't evidence that the user left.
        guard now.timeIntervalSince(lastPoll) <= 30 else { return nil }
        return interval(start: lastInput, end: input)
    }

    private func interval(start: Date, end: Date) -> DateInterval? {
        guard end.timeIntervalSince(start) >= Self.minimum else { return nil }
        return DateInterval(start: start, end: end)
    }
}

public struct ReturnSummary: Sendable {
    public struct Item: Identifiable, Sendable {
        public let row: SessionSections.Row
        public let changed: Date
        public var id: String { row.id }
    }

    public let interval: DateInterval
    public let items: [Item]
    public static let previewCount = 3

    public func visibleItems(expanded: Bool) -> ArraySlice<Item> {
        items.prefix(expanded ? items.count : Self.previewCount)
    }

    /// Use the same filtered rows as the dashboard, including pinned exceptions.
    /// A later turn supersedes the earlier one. Never infer a failure from silence.
    public init(interval: DateInterval, sections: SessionSections, waitingSince: (CodexSession) -> Date? = { _ in nil }) {
        self.interval = interval
        var latest: [String: Item] = [:]
        for row in sections.waiting + sections.recent {
            let session = row.session
            let changed: Date?
            switch row.phase {
            case .attention:
                changed = waitingSince(session) ?? (session.phase == .attention ? session.stateChangedAt : nil)
            case .completed, .interrupted:
                changed = session.stateChangedAt
            default: continue
            }
            guard let changed, changed > interval.start, changed <= interval.end,
                  latest[row.id].map({ $0.changed < changed }) ?? true else { continue }
            latest[row.id] = Item(row: row, changed: changed)
        }
        let priority: [SessionPhase: Int] = [.attention: 0, .interrupted: 1, .completed: 2]
        items = latest.values.sorted {
            let left = priority[$0.row.phase] ?? 3, right = priority[$1.row.phase] ?? 3
            if left != right { return left < right }
            if $0.changed != $1.changed { return $0.changed > $1.changed }
            return $0.id < $1.id
        }
    }
}
