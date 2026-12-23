import Foundation

public enum UsagePeriod: Int, CaseIterable, Sendable {
    case today = 1, week = 7, month = 30

    public func start(at now: Date, calendar: Calendar) -> Date {
        let today = calendar.startOfDay(for: now)
        return calendar.date(byAdding: .day, value: 1 - rawValue, to: today) ?? today
    }
}

public struct TokenCost: Sendable {
    public let input, read, write, output: Double
    public var total: Double { input + read + write + output }

    static func + (lhs: Self, rhs: Self) -> Self {
        Self(input: lhs.input + rhs.input, read: lhs.read + rhs.read,
             write: lhs.write + rhs.write, output: lhs.output + rhs.output)
    }
}

/// Standard text API rates per million tokens, checked 2026-12-23. See docs/agents.md.
/// Price each response before grouping, including the full-request context multiplier.
enum TokenPrices {
    static func estimate(agent: AgentKind, model: String, usage: TokenUsage, hourWrites: Int64 = 0) -> TokenCost? {
        let input = usage.input, read = usage.cachedInput, write = usage.cacheWriteInput
        guard input >= 0, usage.total >= input, usage.total - input == usage.output,
              (0...input).contains(read), (0...(input - read)).contains(write),
              (0...write).contains(hourWrites), usage.output >= 0 else { return nil }
        let base: Double, cached: Double
        switch (agent, model) {
        case (.codex, "gpt-6.3-astra"), (.codex, "gpt-6.2-astra"): (base, cached) = (8, 0.4)
        case (.codex, "gpt-6.2-sol"), (.codex, "gpt-6.1-sol"): (base, cached) = (2, 0.1)
        case (.codex, "gpt-6-astra"): (base, cached) = (10, 1)
        case (.codex, "gpt-6-sol"): (base, cached) = (2, 0.2)
        case (.claude, "claude-opus-5-6"), (.claude, "claude-opus-5-5"): (base, cached) = (4, 0.2)
        case (.claude, "claude-opus-5"): (base, cached) = (5, 0.5)
        case (.claude, "claude-sonnet-5-6"), (.claude, "claude-sonnet-5-5"): (base, cached) = (2, 0.1)
        case (.claude, "claude-sonnet-5"): (base, cached) = (2, 0.2)
        case (.claude, "claude-sonnet-4-6"): (base, cached) = (3, 0.3)
        case (.claude, "claude-fable-5-2"): (base, cached) = (8, 0.2)
        case (.claude, "claude-haiku-5-5"): (base, cached) = input > 100_000 ? (0.5, 0.05) : (0.1, 0.01)
        default: return nil
        }
        let long = agent == .codex && input > 272_000
        let fresh = Double(input - read - write) * base
        let writes = (Double(write - hourWrites) * 1.25 + Double(hourWrites) * 2) * base
        let scale = (long ? 2.0 : 1.0) / 1_000_000
        let completion = Double(usage.output) * base * 5 * (long ? 1.5 : 1)
        return TokenCost(input: fresh * scale, read: Double(read) * cached * scale,
                         write: writes * scale, output: completion / 1_000_000)
    }
}

public struct PeriodTotals: Sendable {
    public private(set) var tokens = TokenUsage()
    public private(set) var cost: TokenCost?
    public var usd: Double? { cost?.total }
    public private(set) var unpriced: Int64 = 0
    public private(set) var inferred: Int64 = 0
    public private(set) var responses = 0
    public init() {}

    @discardableResult
    mutating func add(_ value: TokenUsage, price: TokenCost?, fromTurn: Bool) -> Bool {
        guard let sum = tokens.adding(value) else { return false }
        tokens = sum
        if let price { cost = cost.map { $0 + price } ?? price } else { unpriced += value.total }
        if fromTurn { inferred += value.total }
        responses += 1
        return true
    }
}

public struct PeriodSummary: Sendable {
    public init() {}
    public struct Group: Sendable {
        public fileprivate(set) var total = PeriodTotals()
        public fileprivate(set) var models: [String: PeriodTotals] = [:]
    }
    public private(set) var total = PeriodTotals()
    public private(set) var daily: [Date: PeriodTotals] = [:]
    public private(set) var groups: [String: Group] = [:]

    mutating func include(_ event: UsageEvent, source: String, day: Date) -> Bool {
        func append(_ target: inout PeriodTotals) -> Bool {
            target.add(event.tokens, price: event.price, fromTurn: event.fromTurn)
        }
        guard append(&total) else { return false }
        _ = append(&daily[day, default: PeriodTotals()])
        _ = append(&groups[source, default: Group()].total)
        _ = append(&groups[source, default: Group()].models[event.model, default: PeriodTotals()])
        return true
    }
}

struct UsageEvent: Sendable {
    var claudeSession: String?
    var folder: String?
    let time: Date
    let model: String
    let tokens: TokenUsage
    let price: TokenCost?
    let fromTurn: Bool
}

public struct UsageProject: Hashable, Sendable {
    public let path: String?
    public var name: String { path.map { ($0 as NSString).lastPathComponent } ?? "Unknown project" }
    public static let unknown = UsageProject(path: nil)
}

public struct UsageHistory: Sendable {
    public let checked: Date
    public let calendar: Calendar
    public internal(set) var skipped = 0
    public internal(set) var files = 0
    private var periods: [UsagePeriod: PeriodSummary] = [:]
    private var projects: [UsagePeriod: [UsageProject: PeriodSummary]] = [:]
    public subscript(_ period: UsagePeriod) -> PeriodSummary { periods[period] ?? PeriodSummary() }
    public func byProject(_ period: UsagePeriod) -> [UsageProject: PeriodSummary] { projects[period] ?? [:] }

    init(checked: Date, calendar: Calendar) {
        self.checked = checked
        self.calendar = calendar
    }

    mutating func include(_ event: UsageEvent, source: String, project: UsageProject, starts: [UsagePeriod: Date]) {
        guard event.time <= checked, event.time >= (starts[.month] ?? .distantPast) else { return }
        let day = calendar.startOfDay(for: event.time)
        for (period, start) in starts where event.time >= start {
            guard periods[period, default: PeriodSummary()].include(event, source: source, day: day) else {
                skipped += 1
                continue
            }
            // Same accepted response, price and calendar day as the all-project summary.
            _ = projects[period, default: [:]][project, default: PeriodSummary()].include(event, source: source, day: day)
        }
    }

    public static func demo(now: Date = Date()) -> UsageHistory {
        var result = UsageHistory(checked: now, calendar: .current)
        let starts = Dictionary(uniqueKeysWithValues: UsagePeriod.allCases.map { ($0, $0.start(at: now, calendar: .current)) })
        for (source, model, input, price) in [("Codex", "gpt-example", 234000, 1.25), ("TeamClaude", "opus-example", 235000, 3.5), ("TeamClaude", "sonnet-example", 41000, 0.45)] {
            let count = Int64(input)
            let cost = TokenCost(input: price * 0.6, read: price * 0.1, write: 0, output: price * 0.3)
            let project = UsageProject(path: model == "sonnet-example" ? "/demo/projects/billing-core" : "/demo/projects/orbit-api")
            result.include(UsageEvent(time: now, model: model, tokens: TokenUsage(input: count, cachedInput: count / 2, output: 1000, total: count + 1000), price: cost, fromTurn: false), source: source, project: project, starts: starts)
        }
        result.files = 3
        return result
    }
}
