import Foundation

/// Which finished turns the user has looked at. A mark belongs to one turn: when the agent finishes another, the
/// session is new again. Holds session ids and times only.
public struct SeenTurns: Codable, Equatable, Sendable {
    /// Turns finished before the first launch are history, not news.
    private var since: Date
    private var seen: [String: Date] = [:]
    private static let limit = 400

    public init(since: Date = Date()) { self.since = since }

    public func isNew(_ session: CodexSession) -> Bool {
        guard session.phase == .completed, let finished = session.stateChangedAt, finished > since else { return false }
        return finished > seen[session.identity] ?? .distantPast
    }

    public mutating func mark(_ sessions: [CodexSession]) {
        for session in sessions { if let finished = session.stateChangedAt { seen[session.identity] = finished } }
        guard seen.count > Self.limit else { return }
        // Forgetting a mark must not make an old turn new again.
        let sorted = seen.sorted { $0.value > $1.value }
        since = max(since, sorted[Self.limit].value)
        seen = Dictionary(uniqueKeysWithValues: sorted.prefix(Self.limit).map { ($0.key, $0.value) })
    }
}
