import Foundation

/// A part of the dashboard that can be moved, hidden or kept open.
public enum DashboardBlock: String, Codable, CaseIterable, Identifiable, Sendable {
    case agents, vpn, limits, usageByModel, load, quickping, worktrees

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .agents: return "Agents"
        case .vpn: return "VPN and protection"
        case .limits: return "Usage limits"
        case .usageByModel: return "Usage & costs"
        case .load: return "CPU and memory load"
        case .quickping: return "Quickping"
        case .worktrees: return "Agent worktrees"
        }
    }
}

/// What the user chose to see. Stored locally; it changes only the view, not what is monitored.
public struct DashboardLayout: Equatable, Sendable {
    /// Always contains every block exactly once.
    public private(set) var order: [DashboardBlock]
    public private(set) var hidden: Set<DashboardBlock>
    /// Blocks other than agents show one summary line until opened.
    public private(set) var expanded: Set<DashboardBlock>
    /// `pinKey` values of projects and sessions.
    public private(set) var pinned: Set<String>
    public private(set) var muted: Set<String>

    public init(order: [DashboardBlock] = DashboardBlock.allCases, hidden: Set<DashboardBlock> = [],
                expanded: Set<DashboardBlock> = [], pinned: Set<String> = [], muted: Set<String> = []) {
        self.order = Self.complete(order)
        self.hidden = hidden
        self.expanded = expanded
        self.pinned = pinned.subtracting(muted)
        self.muted = muted
    }

    /// Older layouts had model usage inside limits. Keep them adjacent until the user moves either card.
    private static func complete(_ order: [DashboardBlock]) -> [DashboardBlock] {
        var seen: Set<DashboardBlock> = []
        var blocks = order.filter { seen.insert($0).inserted }
        if !seen.contains(.usageByModel), let limits = blocks.firstIndex(of: .limits) {
            blocks.insert(.usageByModel, at: limits + 1)
            seen.insert(.usageByModel)
        }
        return blocks + DashboardBlock.allCases.filter { !seen.contains($0) }
    }

    /// Runtime capability only. Both editions share preferences, including the saved VPN position.
    public var vpnAvailable = true
    public var available: [DashboardBlock] { vpnAvailable ? order : order.filter { $0 != .vpn } }
    public var visible: [DashboardBlock] { order.filter(isVisible) }

    public mutating func useCompactPanel() {
        for block in available {
            setVisible(block, [.agents, .load, .limits, .usageByModel].contains(block))
        }
    }

    public func isVisible(_ block: DashboardBlock) -> Bool { (vpnAvailable || block != .vpn) && !hidden.contains(block) }

    public mutating func setVisible(_ block: DashboardBlock, _ visible: Bool) {
        if visible { hidden.remove(block) } else { hidden.insert(block) }
    }

    public mutating func setExpanded(_ block: DashboardBlock, _ open: Bool) {
        if open { expanded.insert(block) } else { expanded.remove(block) }
    }

    /// `offsets` and `destination` follow SwiftUI's `onMove`.
    public mutating func move(from offsets: IndexSet, to destination: Int) {
        var blocks = available
        let valid = offsets.filter { blocks.indices.contains($0) }
        let moving = valid.map { blocks[$0] }
        let target = min(max(0, destination), blocks.count) - valid.filter { $0 < destination }.count
        blocks.removeAll { moving.contains($0) }
        blocks.insert(contentsOf: moving, at: target)
        replaceAvailable(blocks)
    }

    private mutating func replaceAvailable(_ blocks: [DashboardBlock]) {
        let vpnIndex = vpnAvailable ? nil : order.firstIndex(of: .vpn)
        order = blocks
        if let vpnIndex { order.insert(.vpn, at: vpnIndex) }
    }

    /// Swaps with the nearest visible neighbour, so one step always changes what is on screen.
    public mutating func step(_ block: DashboardBlock, up: Bool) {
        var blocks = available
        let shown = blocks.filter { !hidden.contains($0) || $0 == block }
        guard let place = shown.firstIndex(of: block), shown.indices.contains(place + (up ? -1 : 1)),
              let from = blocks.firstIndex(of: block), let to = blocks.firstIndex(of: shown[place + (up ? -1 : 1)]) else { return }
        blocks.remove(at: from)
        blocks.insert(block, at: to)
        replaceAvailable(blocks)
    }

    public func canStep(_ block: DashboardBlock, up: Bool) -> Bool {
        var copy = self
        copy.step(block, up: up)
        return copy.order != order
    }

    public mutating func setPinned(_ key: String, _ on: Bool) {
        if on { pinned.insert(key); muted.remove(key) } else { pinned.remove(key) }
    }

    public mutating func setMuted(_ key: String, _ on: Bool) {
        if on { muted.insert(key); pinned.remove(key) } else { muted.remove(key) }
    }
}

extension DashboardLayout: Codable {
    private enum CodingKeys: String, CodingKey { case order, hidden, expanded, pinned, muted }

    /// Unknown block names (saved by another version) are skipped rather than resetting the layout.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func strings(_ key: CodingKeys) -> [String] { (try? values.decodeIfPresent([String].self, forKey: key)) ?? [] }
        func blocks(_ key: CodingKeys) -> [DashboardBlock] { strings(key).compactMap(DashboardBlock.init(rawValue:)) }
        self.init(order: blocks(.order), hidden: Set(blocks(.hidden)), expanded: Set(blocks(.expanded)),
                  pinned: Set(strings(.pinned)), muted: Set(strings(.muted)))
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(order.map(\.rawValue), forKey: .order)
        try values.encode(hidden.map(\.rawValue).sorted(), forKey: .hidden)
        try values.encode(expanded.map(\.rawValue).sorted(), forKey: .expanded)
        try values.encode(pinned.sorted(), forKey: .pinned)
        try values.encode(muted.sorted(), forKey: .muted)
    }
}

public extension CodexSession {
    /// A new session may already be waiting by the time the directory is scanned.
    /// Ignore questions that predate monitoring and unchanged requests on subsequent polls.
    func needsAttentionNotification(previous: CodexSession?, monitoringSince: Date, now: Date = Date()) -> Bool {
        guard phase == .attention, previous?.phase != .attention, let changed = stateChangedAt else { return false }
        return changed >= monitoringSince && (0..<60).contains(now.timeIntervalSince(changed))
    }

    var sessionKey: String { "session:\(identity)" }
    /// Nil when the agent did not record a project folder.
    var projectKey: String? { projectPath.flatMap { $0.isEmpty ? nil : "project:\($0)" } }
}

/// Sessions grouped by what the user has to do about them.
public struct SessionSections: Sendable {
    public struct Row: Identifiable, Sendable {
        public var session: CodexSession
        public var phase: SessionPhase
        public var isPinned: Bool
        public var id: String { session.identity }
    }

    public var waiting: [Row] = []
    public var working: [Row] = []
    /// Pinned first, then a silent running turn, then by activity.
    public var recent: [Row] = []
    public var mutedCount = 0
    public var mutedActive = 0

    /// A journal is silent while its agent waits for an answer, so silence alone does not end the wait.
    public static let waitingWindow: TimeInterval = 4 * 3_600
    static let silentWindow: TimeInterval = 3_600

    public init(sessions: [CodexSession], layout: DashboardLayout = DashboardLayout(), agent: AgentKind? = nil,
                showFinished: Bool = true, now: Date = Date(), phase: (CodexSession) -> SessionPhase) {
        for session in sessions where agent == nil || session.agent == agent {
            var shown = phase(session)
            if shown == .stale, Self.isWaiting(session, at: now) { shown = .attention }
            let keys = [session.sessionKey, session.projectKey].compactMap { $0 }
            // Pinning one session wins over hiding its project.
            let pinnedSession = layout.pinned.contains(session.sessionKey)
            if !pinnedSession, keys.contains(where: layout.muted.contains) {
                mutedCount += 1
                if shown == .running || shown == .attention { mutedActive += 1 }
                continue
            }
            let row = Row(session: session, phase: shown, isPinned: keys.contains(where: layout.pinned.contains))
            switch shown {
            case .attention: waiting.append(row)
            case .running: working.append(row)
            case .completed where !showFinished: break
            default: recent.append(row)
            }
        }
        func date(_ row: Row) -> Date { row.session.lastActivity ?? row.session.stateChangedAt ?? .distantPast }
        func silent(_ row: Row) -> Bool { row.phase == .stale && now.timeIntervalSince(date(row)) < Self.silentWindow }
        // Stable while agents write: working sessions keep their place instead of jumping on every event.
        func steady(_ lhs: Row, _ rhs: Row) -> Bool {
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
            if lhs.session.projectName != rhs.session.projectName { return lhs.session.projectName < rhs.session.projectName }
            return lhs.id < rhs.id
        }
        waiting.sort(by: steady)
        working.sort(by: steady)
        recent.sort { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
            if silent(lhs) != silent(rhs) { return silent(lhs) }
            return date(lhs) != date(rhs) ? date(lhs) > date(rhs) : lhs.id < rhs.id
        }
    }

    /// Nothing was written since the request, and the request is not from another day.
    public static func isWaiting(_ session: CodexSession, at now: Date) -> Bool {
        guard session.phase == .attention, let asked = session.stateChangedAt else { return false }
        return (session.lastActivity ?? asked) <= asked.addingTimeInterval(2) && now.timeIntervalSince(asked) < waitingWindow
    }

    /// Rows shown before "show all": `limit` rows, but never fewer than the pinned ones.
    public func recent(limit: Int) -> [Row] {
        Array(recent.prefix(max(limit, recent.filter(\.isPinned).count)))
    }
}

public extension SessionSections {
    /// Sessions already shown in a return summary or a focused card stay out of the regular list.
    func excluding(_ identities: Set<String>) -> Self {
        guard !identities.isEmpty else { return self }
        var copy = self
        copy.waiting.removeAll { identities.contains($0.id) }
        copy.working.removeAll { identities.contains($0.id) }
        copy.recent.removeAll { identities.contains($0.id) }
        return copy
    }

    /// Search beyond the collapsed Recent list, without bypassing visibility or the agent filter.
    func visibleRow(for identity: String) -> Row? {
        waiting.first { $0.id == identity } ?? working.first { $0.id == identity } ?? recent.first { $0.id == identity }
    }
}
