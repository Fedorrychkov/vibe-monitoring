import Foundation

/// What the app remembers about a task. The code lives in the private checkout until the user takes or removes it.
public struct AgentTask: Codable, Identifiable, Equatable, Sendable {
    public enum State: String, Codable, Sendable {
        case queued, running
        /// Finished or stopped with changes to look at.
        case ready
        /// Nothing to use: see `issue`.
        case failed
        case applied, branched
    }
    public struct Step: Codable, Equatable, Sendable {
        public let date: Date
        public let phase: String
        public let attempt: Int
        let key: String
        let argument: String
        let detail: String
        public var isProblem: Bool { key.hasPrefix("The check") || key == "The review found a problem" }
        public func description(in ui: AppLanguage) -> String { ui.string(key) + argument + (detail.isEmpty ? "" : ui.string(detail)) }
    }

    public let id: UUID
    public let folder: String
    public let goal: String
    public var agent: LocalAssistant
    public var command: String
    public var state = State.queued
    public let created: Date
    public var started: Date?
    public var finished: Date?
    public var steps: [Step] = []
    public var summary = ""
    public var issue: String?
    public var test: TaskHarness.Check?
    public var review: String?
    public var verdict: ReviewVerdict?
    /// Ties saved results to the patch they describe.
    public var fingerprint: String?
    public var expectedCommit: String?
    public var expectedBranch: String?
    public var sourceBranch: String?
    public var savedBranch: String?
    public var feedback = ""
    public var seen = false

    public init(folder: String, goal: String, agent: LocalAssistant, command: String, now: Date = Date()) {
        id = UUID()
        self.folder = folder
        self.goal = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        self.agent = agent
        self.command = command
        created = now
    }

    public var project: String { (folder as NSString).lastPathComponent }
    public var title: String { String(goal.split(separator: "\n").first ?? "").trimmingCharacters(in: .whitespaces) }
    public var isActive: Bool { state == .queued || state == .running }
    public var isOver: Bool { state == .applied || state == .branched }
    public var needsUser: Bool { (state == .ready || state == .failed) && !seen }

    /// A green sign needs both: the project's own check and a review without a blocker.
    public var isClean: Bool { test?.outcome == .passed && verdict == .clear }

    public mutating func record(_ update: TaskAutomation.Update, now: Date = Date()) {
        steps.append(Step(date: now, phase: update.phase.rawValue, attempt: update.attempt, key: update.messageKey,
                          argument: update.argument, detail: update.detail))
        steps = Array(steps.suffix(60))
        if !update.summary.isEmpty { summary = String(update.summary.prefix(6000)) }
        // Until an edit lands, the previous results still describe the current patch.
        guard update.phase != .coding else { return }
        fingerprint = update.task.changes?.fingerprint
        test = update.task.test.map { TaskHarness.Check(command: $0.command, status: $0.status, log: String($0.log.suffix(16_000)), outcome: $0.outcome) }
        review = update.task.review?.replies.last.map { String($0.text.prefix(16_000)) }
        verdict = update.task.review?.verdict
    }

    /// The app quit, was stopped, or the agent failed. Earlier finished edits stay usable.
    public mutating func end(_ problem: String?, now: Date = Date()) {
        issue = problem
        finished = now
        seen = false
        state = fingerprint == nil ? .failed : .ready
    }

    public var commitMessage: String {
        let head = title.count <= 72 ? title : String(title.prefix(71)) + "…"
        return head == goal ? head : head + "\n\n" + goal
    }
}

/// Task records as separate files, so one damaged file cannot hide the others.
public struct AgentTaskFiles: Sendable {
    public let root: URL
    public init(root: URL) { self.root = root }

    private func file(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString + ".json") }

    public func load() -> [AgentTask] {
        let names = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return names.filter { $0.pathExtension == "json" }
            .compactMap { url -> AgentTask? in
                guard let task = try? JSONDecoder().decode(AgentTask.self, from: Data(contentsOf: url)),
                      url.deletingPathExtension().lastPathComponent == task.id.uuidString else { return nil }
                return task
            }
            .map { task -> AgentTask in
                guard task.isActive else { return task }
                var task = task
                task.end("VibeMonitoring was closed while the agent worked.")
                return task
            }
            .sorted { $0.created > $1.created }
    }

    public func save(_ task: AgentTask) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(task).write(to: file(task.id), options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file(task.id).path)
    }

    public func remove(_ id: UUID) { try? FileManager.default.removeItem(at: file(id)) }
}

/// What the start screen shows about a folder before anything runs.
public struct TaskProject: Equatable, Sendable {
    public let branch: String
    public let uncommitted: Int
    public let checks: [String]
    public let commit: String
    public init(branch: String, uncommitted: Int, checks: [String], commit: String = "") {
        self.commit = commit
        self.branch = branch
        self.uncommitted = uncommitted
        self.checks = checks
    }

    /// Nil when the folder is not a Git root on a branch with a commit.
    public static func read(_ folder: String) async -> Self? {
        guard let info = try? await TaskWorktree.projectInfo(folder) else { return nil }
        let status = await GitRunner().run(["-C", folder, "status", "--porcelain=v1"])
        return Self(branch: info.branch, uncommitted: status.status == 0 ? status.output.split(separator: "\n").count : 0, checks: info.checks, commit: info.commit)
    }
}

public extension DemoData {
    static func tasks(now: Date = Date()) -> (tasks: [AgentTask], patch: ReviewSnapshot) {
        func task(_ project: String, _ goal: String, _ agent: LocalAssistant, _ ago: TimeInterval, _ state: AgentTask.State) -> AgentTask {
            var value = AgentTask(folder: "/demo/projects/" + project, goal: goal, agent: agent, command: "npm test", now: now.addingTimeInterval(-ago))
            value.state = state
            value.sourceBranch = "main"
            return value
        }
        func step(_ phase: TaskAutomation.Phase, _ key: String, _ ago: TimeInterval, _ argument: String = "", attempt: Int = 1) -> AgentTask.Step {
            .init(date: now.addingTimeInterval(-ago), phase: phase.rawValue, attempt: attempt, key: key, argument: argument, detail: "")
        }
        let text = """
        diff --git a/src/filter.ts b/src/filter.ts
        --- a/src/filter.ts
        +++ b/src/filter.ts
        @@ -12,7 +12,9 @@ export function visible(projects: Project[], tasks: Task[]) {
           const active = tasks.filter(matches);
        -  return projects.filter((p) => active.some((t) => t.project === p.id));
        +  // Navigation lists every project; the filter only narrows the board.
        +  return { projects, tasks: active };
         }
        diff --git a/src/filter.test.ts b/src/filter.test.ts
        --- a/src/filter.test.ts
        +++ b/src/filter.test.ts
        @@ -30,3 +30,8 @@ describe("filter", () => {
        +  it("keeps projects when nothing matches", () => {
        +    const result = visible([orbit, studio], []);
        +    expect(result.projects).toHaveLength(2);
        +  });
         });

        """
        let patch = ReviewSnapshot(folder: "", scope: .staged, head: "", patch: text, warnings: "", fingerprint: "demo")
        var ready = task("studio-web", "Projects disappear from the sidebar when a filter has no matches. Fix it and add a test.", .claude, 900, .ready)
        ready.fingerprint = "demo"
        ready.summary = "The sidebar was built from the filtered tasks, so a filter without matches emptied it. It now uses the full project list, and the filter only narrows the board. Added a test with two projects and no matching tasks."
        ready.test = .init(command: "npm test", status: 0, log: "Tests  42 passed (42)\n", outcome: .passed)
        ready.verdict = .clear
        ready.review = "REVIEWED\nBoth callers of visible() were updated. Not visible from the diff: snapshot tests of the sidebar."
        var running = task("billing-core", "Add CSV export for invoices with the same columns as the PDF", .codex, 260, .running)
        running.steps = [step(.coding, "Reading and editing the code", 250), step(.testing, "Running ", 95, "npm test"),
                         step(.testing, "The check failed", 60), step(.coding, "Fixing what the check found", 48, attempt: 2)]
        var saved = task("docs-site", "Update the install guide for the new version", .codex, 86_400, .branched)
        saved.savedBranch = "agent/update-the-install-guide"
        saved.seen = true
        return ([ready, running, saved], patch)
    }
}
