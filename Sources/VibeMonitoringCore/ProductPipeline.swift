import Foundation

/// A queue of human checkpoints. A CLI answer can inform a decision but cannot advance a step.
public struct ProductPipeline: Codable, Equatable, Sendable {
    public enum Kind: String, CaseIterable, Codable, Sendable {
        case plan = "Plan", review = "AI review", checks = "GitHub CI", manual = "Manual check"
    }

    public struct Step: Codable, Equatable, Identifiable, Sendable {
        public let id: UUID
        public let kind: Kind
        public let instruction: String
        public let checkout: String?
        public init(kind: Kind, instruction: String, checkout: String? = nil) {
            self.id = UUID()
            self.kind = kind
            self.instruction = instruction
            self.checkout = kind == .checks ? checkout : nil
        }

        public var prompt: String? {
            switch kind {
            case .plan: return "Make a plan. Separate requirements, hypotheses and unanswered questions. Ask for missing context.\n" + instruction
            case .review: return "Review the evidence below independently. Report specific defects and missing tests. If evidence is insufficient, say so. Do not claim to have run checks.\n" + instruction
            case .checks, .manual: return nil
            }
        }
    }

    /// An explicitly linked journal snapshot. One session may span several pieces of work.
    public struct Usage: Codable, Equatable, Sendable {
        public let identity: String
        public let source: String
        public let tokens: Int64
        public let partial: Bool
        public let estimatedUSD: Double?
        public init?(_ session: CodexSession) {
            guard let usage = session.usage, usage.total > 0 else { return nil }
            identity = session.identity
            source = session.usageSource + " · " + session.shortID
            tokens = usage.total
            partial = session.isPartialHistory
            estimatedUSD = session.estimatedUSD
        }
    }

    public struct Result: Codable, Equatable, Identifiable, Sendable {
        public let id: UUID
        public let date: Date
        public let step: Step
        public let usage: Usage?
        public let evidence: String
        public let head: String?
    }

    public struct Check: Equatable, Sendable {
        public let path: String
        public let head: String
        public init?(tree: AgentWorktree, checks: GitHubReport.Checks?, scanned: Date?, now: Date = Date()) {
            guard let scanned, (0...90).contains(now.timeIntervalSince(scanned)), checks == .success,
                  tree.status?.isDirty == false, let head = tree.entry.head, !head.isEmpty else { return nil }
            self.path = tree.path
            self.head = head
        }
    }

    public private(set) var steps: [Step] = []
    public private(set) var results: [Result] = []
    public private(set) var pauseReason: String?
    public init() {}

    public mutating func add(_ step: Step) {
        guard !step.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              step.kind != .checks || step.checkout?.hasPrefix("/") == true else { return }
        steps.append(step)
    }

    public mutating func remove(_ id: UUID) {
        steps.removeAll { $0.id == id }
        if steps.isEmpty { pauseReason = nil }
    }

    public mutating func moveUp(_ id: UUID) {
        guard let index = steps.firstIndex(where: { $0.id == id }), index > 0 else { return }
        steps.swapAt(index, index - 1)
    }

    public mutating func pause(_ reason: String?) {
        guard !steps.isEmpty else { return }
        pauseReason = reason
    }

    @discardableResult
    public mutating func accept(_ id: UUID, evidence: String, check: Check? = nil, usage: Usage? = nil, date: Date = Date()) -> Bool {
        guard pauseReason == nil, let step = steps.first, step.id == id,
              !evidence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if step.kind == .checks {
            guard let check, check.path == step.checkout else { return false }
        }
        if let usage, results.contains(where: { $0.usage?.identity == usage.identity }) { return false }
        results.insert(Result(id: UUID(), date: date, step: step, usage: usage, evidence: evidence,
                              head: step.kind == .checks ? check?.head : nil), at: 0)
        steps.removeFirst()
        return true
    }
}
