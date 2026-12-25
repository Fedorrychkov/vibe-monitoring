import Foundation

public enum SessionPhase: String, Codable, Sendable {
    case running, completed, interrupted, attention, unknown, stale

    public var title: String {
        switch self {
        case .running: return "Active turn"
        case .completed: return "Turn finished"
        case .interrupted: return "Interrupted"
        case .attention: return "Needs attention"
        case .unknown: return "No turn signal"
        case .stale: return "No recent signal"
        }
    }
}

/// Why an agent stopped for the user, when its journal or hook says so.
public enum AttentionReason: Sendable, Equatable {
    case question, plan, command, lengthLimit, refusal, error

    public var title: String {
        switch self {
        case .question: return "Asks a question"
        case .plan: return "Has a plan to approve"
        case .command: return "Asks for permission"
        case .lengthLimit: return "Stopped at the length limit"
        case .refusal: return "Model declined to answer"
        case .error: return "Stopped with an error"
        }
    }
}

/// Task names the agents keep themselves. They paraphrase the conversation, so they stay on screen and in memory.
public enum SessionTitle {
    public static func clean(_ text: String?) -> String? {
        guard let text else { return nil }
        let visible = String(String.UnicodeScalarView(text.unicodeScalars.map { scalar -> Unicode.Scalar in
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: return " "
            default: return scalar
            }
        }))
        let words = visible.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return words.isEmpty ? nil : String(words.prefix(160))
    }
}

public struct TokenUsage: Equatable, Codable, Sendable {
    public var input: Int64
    public var cachedInput: Int64
    public var cacheWriteInput: Int64
    public var output: Int64
    public var reasoningOutput: Int64
    public var total: Int64

    public init(input: Int64 = 0, cachedInput: Int64 = 0, cacheWriteInput: Int64 = 0,
                output: Int64 = 0, reasoningOutput: Int64 = 0, total: Int64 = 0) {
        self.input = input
        self.cachedInput = cachedInput
        self.cacheWriteInput = cacheWriteInput
        self.output = output
        self.reasoningOutput = reasoningOutput
        self.total = total
    }
}

public struct UsageWindow: Equatable, Sendable {
    public let usedPercent: Double
    public let minutes: Int?
    public let resetsAt: Date?
    /// Overrides the duration-based title (e.g. "Spend limit").
    public let label: String?

    public init(usedPercent: Double, minutes: Int? = nil, resetsAt: Date? = nil, label: String? = nil) {
        self.usedPercent = usedPercent
        self.minutes = minutes
        self.resetsAt = resetsAt
        self.label = label
    }

    public var title: String {
        if let label { return label }
        guard let minutes else { return "Usage window" }
        if minutes == 10_080 { return "Weekly window" }
        if minutes % 60 == 0 { return "\(minutes / 60)h window" }
        return "\(minutes)m window"
    }
}

public enum AgentKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case codex, claude, cursor, gemini, qwen, opencode, cline

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .codex: return "Codex"
        case .claude: return "Claude Code"
        // Renamed Grok Build on 2026-11-30; transcripts stay where Cursor wrote them.
        case .cursor: return "Grok Build (Cursor)"
        case .gemini: return "Gemini CLI"
        case .qwen: return "Qwen Code"
        case .opencode: return "OpenCode"
        case .cline: return "Cline / Roo Code"
        }
    }

    /// Readers written from each agent's public source and fictional samples, not yet confirmed
    /// against a real installation.
    public var isExperimental: Bool {
        switch self {
        case .codex, .claude, .cursor: return false
        case .gemini, .qwen, .opencode, .cline: return true
        }
    }
}

/// A locally observed agent session. The name predates Claude Code and Cursor support.
public struct CodexSession: Identifiable, Sendable {
    public var id: String
    public var agent: AgentKind
    /// Shown when no project path is known (e.g. a Cursor folder name that does not resolve on disk).
    public var fallbackName: String?
    public var projectPath: String?
    var cursorWorkspaceKey: String?
    public var model: String?
    public var origin: String?
    public enum ClaudeRoute: Sendable { case standard, team, unavailable }
    public var claudeRoute: ClaudeRoute = .standard
    public var phase: SessionPhase = .unknown
    /// Name given by the agent or the user. Nil when the agent does not record one.
    public var title: String?
    /// Meaningful only while `phase` is `.attention`.
    public var attention: AttentionReason?
    /// Claude Code: the latest tool call without a recorded result, if that tool can ask for permission.
    var openToolSince: Date?
    var permissionMode: String?
    public var activeTurnID: String?
    public var lastActivity: Date?
    public var stateChangedAt: Date?
    public var turnDuration: TimeInterval?
    public var usage: TokenUsage?
    var modelUsage: [String: ModelUsage] = [:]
    var lastModelTotal: Int64?
    var firstModelBaseline: Int64?
    public internal(set) var readFullBreakdown = false
    public internal(set) var hasCostSnapshot = false
    public internal(set) var estimatedUSD: Double?
    public var usageObservedAt: Date?
    public var contextWindow: Int?
    public var primaryWindow: UsageWindow?
    public var secondaryWindow: UsageWindow?
    public var limitsObservedAt: Date?
    public var plan: String?
    public var isPartialHistory = true
    /// Background subagents still working after the main turn ended (Claude Code).
    public var backgroundAgents = 0
    public var foregroundAgents = 0
    public var activeSubagentCount: Int { backgroundAgents + foregroundAgents }

    public init(id: String, agent: AgentKind = .codex) {
        self.id = id
        self.agent = agent
    }

    public var projectName: String {
        guard let projectPath, !projectPath.isEmpty else { return fallbackName ?? "\(agent.title) session" }
        return URL(fileURLWithPath: projectPath).lastPathComponent
    }

    public var shortID: String { String(id.prefix(8)) }
    public var identity: String { "\(agent.rawValue):\(id)" }

    public var statusTimestamp: Date? {
        phase == .completed || phase == .interrupted ? stateChangedAt : lastActivity
    }

    public func displayPhase(at now: Date = Date(), staleAfter: TimeInterval = 180) -> SessionPhase {
        guard phase == .running || phase == .attention else { return phase }
        guard let lastActivity, now.timeIntervalSince(lastActivity) <= staleAfter else { return .stale }
        return phase
    }
}

public extension CodexSession {
    /// In other modes Claude Code decides by itself. A long tool call there is only a long tool call.
    private static let askingModes: Set<String> = ["default", "manual", "acceptEdits", "plan"]

    /// Claude Code does not record a permission prompt. A tool call without a result, a silent journal and an idle
    /// process are consistent with one, and also with a command that waits for something else: a guess, never a fact.
    func mayNeedPermission(load: LoadGroup?, at now: Date = Date()) -> Bool {
        guard agent == .claude, phase == .running, activeSubagentCount == 0,
              let permissionMode, Self.askingModes.contains(permissionMode), let since = openToolSince,
              // Another call of the same message may finish later than this one started.
              (45..<3_600).contains(now.timeIntervalSince(max(since, lastActivity ?? since))) else { return false }
        guard let load, !load.isApproximate else { return true }
        return load.cpu < 10
    }
}

public struct ScanSnapshot: Sendable {
    public var sessions: [CodexSession]
    public var updatedAt: Date
    public var issue: String?
    /// Agents whose journal directory does not exist (not installed or never used).
    public var unavailable: Set<AgentKind>

    public init(sessions: [CodexSession] = [], updatedAt: Date = Date(), issue: String? = nil,
                unavailable: Set<AgentKind> = []) {
        self.sessions = sessions
        self.updatedAt = updatedAt
        self.issue = issue
        self.unavailable = unavailable
    }

    /// Combines per-agent scans. A missing directory for an agent the user does not use is not an issue.
    public static func merged(_ parts: [ScanSnapshot], reportMissing: Set<AgentKind> = []) -> ScanSnapshot {
        var result = ScanSnapshot(updatedAt: parts.map(\.updatedAt).max() ?? Date())
        var issues: [String] = []
        for part in parts {
            result.sessions += part.sessions
            result.unavailable.formUnion(part.unavailable)
            guard let issue = part.issue else { continue }
            if part.unavailable.isDisjoint(with: reportMissing) && !part.unavailable.isEmpty { continue }
            if !issues.contains(issue) { issues.append(issue) }
        }
        // An agent with two stores (Cline) is available when either one is.
        result.unavailable.subtract(result.sessions.map(\.agent))
        result.issue = issues.isEmpty ? nil : issues.joined(separator: " ")
        return result
    }

    public func activeCount(at now: Date = Date(), load: ProcessLoadReport? = nil) -> Int {
        sessions.filter { (load?.displayPhase(for: $0, at: now) ?? $0.displayPhase(at: now)) == .running }.count
    }
}
