import Foundation

/// Per-model counts are a breakdown of the session total. Unattributed tokens stay separate.
public struct ModelUsage: Sendable, Equatable {
    public var tokens: Int64 = 0
    public var estimatedUSD: Double?

    mutating func add(_ value: Int64, cost: Double? = nil) {
        let (sum, overflow) = tokens.addingReportingOverflow(value)
        guard !overflow, sum >= 0 else { return }
        tokens = sum
        if let cost, cost.isFinite, cost >= 0, ((estimatedUSD ?? 0) + cost).isFinite {
            estimatedUSD = (estimatedUSD ?? 0) + cost
        }
    }
}

public extension CodexSession {
    var usageSource: String {
        guard agent == .claude else { return agent.title }
        switch claudeRoute {
        case .team: return "TeamClaude"
        case .standard: return "Claude Code"
        case .unavailable: return "Claude · provider unknown"
        }
    }

    var modelBreakdown: [String: ModelUsage] {
        var result = modelUsage
        var remaining = usage?.total ?? 0
        for item in result.values {
            guard item.tokens <= remaining else { return ["Unattributed": ModelUsage(tokens: usage?.total ?? 0)] }
            remaining -= item.tokens
        }
        if remaining > 0 { result["Unattributed", default: ModelUsage()].add(remaining) }
        return result.filter { $0.value.tokens > 0 || $0.value.estimatedUSD != nil }
    }
}

public struct UsageSummary: Sendable {
    public private(set) var sessions = 0
    public private(set) var models: [String: ModelUsage] = [:]
    public private(set) var tokens: Int64 = 0
    public private(set) var estimatedUSD: Double?
    public private(set) var costReports = 0
    public private(set) var partial = false

    public init(_ items: [CodexSession]) {
        var seen = Set<String>()
        for item in items where seen.insert(item.identity).inserted {
            guard let usage = item.usage else { continue }
            let (total, overflow) = tokens.addingReportingOverflow(usage.total)
            guard !overflow else { partial = true; continue }
            tokens = total
            sessions += 1
            if item.agent == .claude && item.isPartialHistory && !item.hasCostSnapshot { partial = true }
            if let cost = item.estimatedUSD, ((estimatedUSD ?? 0) + cost).isFinite {
                estimatedUSD = (estimatedUSD ?? 0) + cost
                costReports += 1
            }
            for (name, value) in item.modelBreakdown {
                models[name, default: ModelUsage()].add(value.tokens, cost: value.estimatedUSD)
            }
        }
    }
}

/// Claude writes cumulative session snapshots, including cache reads and writes.
struct ClaudeCostState: Decodable {
    struct Model: Decodable {
        let inputTokens, outputTokens, cacheReadInputTokens, cacheCreationInputTokens: Int64?
        let costUSD: Double?
    }
    let sessionId: String
    let totalCostUSD: Double
    let hasUnknownModelCost: Bool?
    let modelUsage: [String: Model]

    func apply(to session: inout CodexSession) -> TokenUsage? {
        guard session.id == sessionId, !modelUsage.isEmpty, modelUsage.count <= 256 else { return nil }
        var totals = TokenUsage()
        var models = [String: ModelUsage]()
        let known = hasUnknownModelCost == false && totalCostUSD.isFinite && totalCostUSD >= 0
        for (name, row) in modelUsage {
            let input = row.inputTokens ?? 0, output = row.outputTokens ?? 0
            let read = row.cacheReadInputTokens ?? 0, write = row.cacheCreationInputTokens ?? 0
            guard [input, output, read, write].allSatisfy({ $0 >= 0 }),
                  let combined = TokenUsage(input: input, total: input)
                    .adding(TokenUsage(input: read, cachedInput: read, total: read))?
                    .adding(TokenUsage(input: write, cacheWriteInput: write, total: write))?
                    .adding(TokenUsage(output: output, total: output)),
                  let sum = totals.adding(combined) else { return nil }
            totals = sum
            models[name, default: ModelUsage()].add(combined.total, cost: known ? row.costUSD : nil)
        }
        session.modelUsage = models
        session.usage = totals
        session.hasCostSnapshot = true
        session.estimatedUSD = known ? totalCostUSD : nil
        return totals
    }
}
