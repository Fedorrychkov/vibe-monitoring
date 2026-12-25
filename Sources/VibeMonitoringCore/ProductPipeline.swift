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

    /// Optional keys keep queues saved by 0.5.11 readable.
    public struct Run: Codable, Equatable, Identifiable, Sendable {
        public let id: UUID
        public let name: String
        public let results: [Result]
    }

    public struct Template: Codable, Equatable, Identifiable, Sendable {
        public let id: UUID
        public let name: String
        public let steps: [Step]
        public init(_ name: String, _ steps: [Step]) {
            self.id = UUID()
            self.name = name
            self.steps = steps
        }
    }

    public private(set) var name: String?
    public private(set) var history: [Run]?
    public private(set) var templates: [Template]?
    public var title: String { name ?? "Custom pipeline" }
    public var sequence: [Step] { results.reversed().map(\.step) + steps }
    public var usedSessions: Set<String> {
        Set((results + (history ?? []).flatMap(\.results)).compactMap { $0.usage?.identity })
    }

    public enum Starter: String, CaseIterable, Identifiable, Sendable {
        case bug = "Fix a bug", feature = "Build a feature", release = "Check a release"
        public var id: String { rawValue }
        public var example: String {
            switch self {
            case .bug: return "Projects disappear after filtering"
            case .feature: return "Search projects by folder name"
            case .release: return "Verify a macOS update"
            }
        }
        public func template(goal: String) -> Template {
            let topic = goal.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = topic.isEmpty ? example : topic
            let steps: [Step]
            switch self {
            case .bug:
                steps = [
                    .init(kind: .manual, instruction: "Reproduce “\(name)”. Record the shortest sequence of actions, what happened and what you expected."),
                    .init(kind: .plan, instruction: "For “\(name)”, suggest the smallest fix and one test that fails before the change. Ask me for the reproduction steps if missing."),
                    .init(kind: .manual, instruction: "Apply the fix in your editor. Repeat the original steps and run the regression test. Record the observed result.")
                ]
            case .feature:
                steps = [
                    .init(kind: .plan, instruction: "Define the smallest useful version of “\(name)”. Include two observable acceptance criteria and an edge case."),
                    .init(kind: .manual, instruction: "Implement “\(name)” in your development tool. Record the changed files and the test you ran."),
                    .init(kind: .review, instruction: "Review the pasted changes for “\(name)” against the acceptance criteria. Identify gaps and propose a test for each."),
                    .init(kind: .manual, instruction: "Resolve review findings and verify both acceptance criteria in the running app.")
                ]
            case .release:
                steps = [
                    .init(kind: .manual, instruction: "For “\(name)”, record the release version, target commit and rollback plan."),
                    .init(kind: .checks, instruction: "Verify successful GitHub checks for the exact release commit on a clean checkout."),
                    .init(kind: .manual, instruction: "Install the candidate on a test device. Check launch, existing data and the main user journey. Record a ship or hold decision.")
                ]
            }
            return Template(name, steps)
        }
    }

    public static func valid(_ step: Step) -> Bool {
        !step.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            step.instruction.utf8.count <= 8000 && (step.kind != .checks || step.checkout?.hasPrefix("/") == true)
    }

    /// Edit only pending work. Repeating a finished run starts with fresh step IDs,
    /// without reusing results, CI evidence or linked session snapshots.
    @discardableResult
    public mutating func configure(_ draft: Template, starting: Bool) -> Bool {
        let title = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 100, !draft.steps.isEmpty, draft.steps.allSatisfy(Self.valid),
              Set(draft.steps.map(\.id)).count == draft.steps.count, starting == steps.isEmpty else { return false }
        if starting {
            if !results.isEmpty {
                history = [Run(id: UUID(), name: self.title, results: results)] + (history ?? [])
                results = []
            }
            pauseReason = nil
        }
        name = title
        steps = draft.steps.map { step in
            if !starting, steps.contains(step) { return step }
            return Step(kind: step.kind, instruction: step.instruction, checkout: step.checkout)
        }
        return true
    }

    @discardableResult
    public mutating func saveTemplate(named name: String) -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 100, !sequence.isEmpty,
              templates?.contains(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) != true else { return false }
        templates = [Template(name, sequence)] + (templates ?? [])
        return true
    }

    public mutating func deleteTemplate(_ id: UUID) { templates?.removeAll { $0.id == id } }

    public private(set) var steps: [Step] = []
    public private(set) var results: [Result] = []
    public private(set) var pauseReason: String?
    public init() {}

    public mutating func add(_ step: Step) {
        guard Self.valid(step), !steps.contains(where: { $0.id == step.id }),
              !results.contains(where: { $0.step.id == step.id }) else { return }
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
        if let usage, usedSessions.contains(usage.identity) { return false }
        results.insert(Result(id: UUID(), date: date, step: step, usage: usage, evidence: evidence,
                              head: step.kind == .checks ? check?.head : nil), at: 0)
        steps.removeFirst()
        return true
    }
}
