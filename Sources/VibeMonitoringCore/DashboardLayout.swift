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

/// One place in the panel and the dashboard. Blocks keep their own order and visibility inside it.
public enum DashboardTab: String, CaseIterable, Identifiable, Sendable {
    case work, usage, mac, network

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .work: return "Work"
        case .usage: return "Usage"
        case .mac: return "Mac"
        case .network: return "Network"
        }
    }
}

public extension DashboardBlock {
    var tab: DashboardTab {
        switch self {
        case .agents, .worktrees: return .work
        case .limits, .usageByModel: return .usage
        case .load: return .mac
        case .vpn, .quickping: return .network
        }
    }
}

/// What the user chose to see. Stored locally; it changes only the view, not what is monitored.
public struct DashboardLayout: Equatable, Sendable {
    /// Always contains every block exactly once.
    public private(set) var order: [DashboardBlock]
    public private(set) var hidden: Set<DashboardBlock>
    /// Usage & costs reads a month of journals when opened, so it stays closed until asked for.
    public private(set) var expanded: Set<DashboardBlock>
    /// Every other block is open in its tab until the user closes it.
    public private(set) var collapsed: Set<DashboardBlock>
    /// `pinKey` values of projects and sessions.
    public private(set) var pinned: Set<String>
    public private(set) var muted: Set<String>

    public init(order: [DashboardBlock] = DashboardBlock.allCases, hidden: Set<DashboardBlock> = [],
                expanded: Set<DashboardBlock> = [], collapsed: Set<DashboardBlock> = [],
                pinned: Set<String> = [], muted: Set<String> = []) {
        self.order = Self.complete(order)
        self.hidden = hidden
        self.expanded = expanded
        self.collapsed = collapsed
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

    public func visible(in tab: DashboardTab) -> [DashboardBlock] { visible.filter { $0.tab == tab } }
    /// Work is always there; an empty tab is not.
    public var tabs: [DashboardTab] { DashboardTab.allCases.filter { $0 == .work || !visible(in: $0).isEmpty } }

    public func isVisible(_ block: DashboardBlock) -> Bool { (vpnAvailable || block != .vpn) && !hidden.contains(block) }

    public mutating func setVisible(_ block: DashboardBlock, _ visible: Bool) {
        if visible { hidden.remove(block) } else { hidden.insert(block) }
    }

    public func isOpen(_ block: DashboardBlock) -> Bool {
        block == .usageByModel ? expanded.contains(block) : !collapsed.contains(block)
    }

    public mutating func setOpen(_ block: DashboardBlock, _ open: Bool) {
        if block == .usageByModel { if open { expanded.insert(block) } else { expanded.remove(block) } }
        else if open { collapsed.remove(block) } else { collapsed.insert(block) }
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

    /// Swaps with the nearest visible neighbour in the same tab, so one step always changes what is on screen.
    public mutating func step(_ block: DashboardBlock, up: Bool) {
        var blocks = available
        let shown = blocks.filter { $0.tab == block.tab && (!hidden.contains($0) || $0 == block) }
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
    private enum CodingKeys: String, CodingKey { case order, hidden, expanded, collapsed, pinned, muted }

    /// Unknown block names (saved by another version) are skipped rather than resetting the layout.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func strings(_ key: CodingKeys) -> [String] { (try? values.decodeIfPresent([String].self, forKey: key)) ?? [] }
        func blocks(_ key: CodingKeys) -> [DashboardBlock] { strings(key).compactMap(DashboardBlock.init(rawValue:)) }
        self.init(order: blocks(.order), hidden: Set(blocks(.hidden)), expanded: Set(blocks(.expanded)),
                  collapsed: Set(blocks(.collapsed)), pinned: Set(strings(.pinned)), muted: Set(strings(.muted)))
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(order.map(\.rawValue), forKey: .order)
        try values.encode(hidden.map(\.rawValue).sorted(), forKey: .hidden)
        try values.encode(expanded.map(\.rawValue).sorted(), forKey: .expanded)
        try values.encode(collapsed.map(\.rawValue).sorted(), forKey: .collapsed)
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
        /// Set for `.attention` when the cause is known.
        public var reason: AttentionReason?
        /// A guess from a silent tool call; see `CodexSession.mayNeedPermission`.
        public var mayNeedPermission = false
        /// A finished turn the user has not looked at.
        public var isNew = false
        public var id: String { session.identity }
        /// Only recent silent turns need checking. Older ones belong to history.
        public fileprivate(set) var isCheck = false
        public fileprivate(set) var isExpanded = false
        public var isActionable: Bool { phase == .attention || phase == .running || isCheck || isNew }
    }

    public var waiting: [Row] = []
    public var working: [Row] = []
    /// The monitor cannot tell: a turn went silent without an end, or may be waiting for permission.
    public var check: [Row] = []
    /// Pinned first, then new results, then by activity.
    public var recent: [Row] = []
    public var mutedCount = 0
    public var mutedActive = 0

    public var all: [Row] { waiting + working + check + recent }
    public var newResults: [Row] { recent.filter(\.isNew) }

    /// A journal is silent while its agent waits for an answer, so silence alone does not end the wait.
    public static let waitingWindow: TimeInterval = 4 * 3_600
    static let silentWindow: TimeInterval = 3_600

    public init(sessions: [CodexSession], layout: DashboardLayout = DashboardLayout(), agent: AgentKind? = nil,
                showFinished: Bool = true, seen: SeenTurns? = nil, expanded: Set<String> = [], now: Date = Date(),
                mayNeedPermission: (CodexSession) -> Bool = { _ in false },
                reason: (CodexSession) -> AttentionReason? = { $0.attention },
                phase: (CodexSession) -> SessionPhase) {
        func date(_ session: CodexSession) -> Date { session.lastActivity ?? session.stateChangedAt ?? .distantPast }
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
            var row = Row(session: session, phase: shown, isPinned: keys.contains(where: layout.pinned.contains))
            row.isExpanded = expanded.contains(row.id)
            switch shown {
            case .attention:
                row.reason = reason(session)
                waiting.append(row)
            case .running, .stale:
                row.mayNeedPermission = mayNeedPermission(session)
                row.isCheck = row.mayNeedPermission || shown == .stale && now.timeIntervalSince(date(session)) < Self.silentWindow
                if row.isCheck { check.append(row) }
                else if shown == .running { working.append(row) }
                else { recent.append(row) }
            case .completed:
                row.isNew = seen?.isNew(session) ?? false
                if showFinished || row.isNew || row.isExpanded { recent.append(row) }
            case .interrupted, .unknown: recent.append(row)
            }
        }
        // Stable while agents write: working sessions keep their place instead of jumping on every event.
        func steady(_ lhs: Row, _ rhs: Row) -> Bool {
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
            if lhs.session.projectName != rhs.session.projectName { return lhs.session.projectName < rhs.session.projectName }
            return lhs.id < rhs.id
        }
        // Whoever has waited longest is first.
        waiting.sort { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
            let left = lhs.session.stateChangedAt ?? .distantPast, right = rhs.session.stateChangedAt ?? .distantPast
            return left != right ? left < right : lhs.id < rhs.id
        }
        working.sort(by: steady)
        check.sort(by: steady)
        recent.sort { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
            // Reading a result clears its badge without moving the open details into history.
            let leftOpen = lhs.isNew || lhs.isExpanded, rightOpen = rhs.isNew || rhs.isExpanded
            if leftOpen != rightOpen { return leftOpen }
            let left = date(lhs.session), right = date(rhs.session)
            return left != right ? left > right : lhs.id < rhs.id
        }
    }

    /// Nothing was written since the request, and the request is not from another day.
    public static func isWaiting(_ session: CodexSession, at now: Date) -> Bool {
        guard session.phase == .attention, let asked = session.stateChangedAt else { return false }
        return (session.lastActivity ?? asked) <= asked.addingTimeInterval(2) && now.timeIntervalSince(asked) < waitingWindow
    }
}

public extension SessionSections {
    /// Sessions already shown in a return summary or a focused card stay out of the regular list.
    func excluding(_ identities: Set<String>) -> Self {
        guard !identities.isEmpty else { return self }
        var copy = self
        copy.waiting.removeAll { identities.contains($0.id) }
        copy.working.removeAll { identities.contains($0.id) }
        copy.check.removeAll { identities.contains($0.id) }
        copy.recent.removeAll { identities.contains($0.id) }
        return copy
    }

    /// Search beyond the collapsed Recent list, without bypassing visibility or the agent filter.
    func visibleRow(for identity: String) -> Row? {
        all.first { $0.id == identity }
    }
}
