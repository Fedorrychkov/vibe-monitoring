import AppKit
import Combine
import SwiftUI
import VibeMonitoringCore

/// Tasks given to an agent from here. Each one works in its own private copy, two at a time, and nothing reaches
/// a project before the user takes the result.
@MainActor
final class TaskBoard: ObservableObject {
    struct Draft: Equatable {
        var folder = ""
        var goal = ""
        var command: String?
    }

    static let parallel = 2
    static let repairs = 2

    @Published private(set) var tasks: [AgentTask] = []
    /// Nil shows the form for a new task.
    @Published var selected: UUID?
    @Published var draft = Draft()
    @Published private(set) var patches: [UUID: ReviewSnapshot] = [:]
    /// Tasks whose result is being applied, saved or removed.
    @Published private(set) var busy: Set<UUID> = []
    @Published private(set) var problem: [UUID: String] = [:]
    @Published private(set) var allowed: Set<String>
    @Published var agent: LocalAssistant { didSet { if remembers { UserDefaults.standard.set(agent.rawValue, forKey: "taskAgent") } } }

    var mayRun: () -> Bool = { true }
    var codexHome: () -> String = { CodexJournalFormat.defaultHome().path }
    var onFinish: (AgentTask) -> Void = { _ in }

    private var runs: [UUID: Task<Void, Never>] = [:]
    private var requests: [UUID: CommandRunner.Request] = [:]
    private var quitObserver: NSObjectProtocol?
    private let files: AgentTaskFiles
    private let demo: Bool
    /// Choices go to the user defaults.
    private let remembers: Bool

    init(demo: Bool, root: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/VibeMonitoring/Harness"), remembers: Bool = true) {
        self.demo = demo
        self.remembers = remembers && !demo
        files = AgentTaskFiles(root: root)
        let prefs = UserDefaults.standard
        allowed = demo ? [] : Set(prefs.stringArray(forKey: "taskAgents") ?? [])
        agent = demo ? .codex : prefs.string(forKey: "taskAgent").flatMap(LocalAssistant.init) ?? .codex
        guard !demo else { return }
        tasks = files.load()
        quitObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.requests.values.forEach { $0.cancel() } }
        }
    }

    var waiting: [AgentTask] { tasks.filter(\.needsUser) }
    var active: [AgentTask] { tasks.filter(\.isActive) }

    // MARK: - Starting

    func command(for folder: String) -> String? {
        (UserDefaults.standard.dictionary(forKey: "taskCommands") as? [String: String])?[folder]
    }

    func useAutomaticCheck() {
        draft.command = nil
        guard remembers else { return }
        var commands = UserDefaults.standard.dictionary(forKey: "taskCommands") as? [String: String] ?? [:]
        commands.removeValue(forKey: draft.folder)
        UserDefaults.standard.set(commands, forKey: "taskCommands")
    }

    func isAllowed(_ agent: LocalAssistant) -> Bool { allowed.contains(agent.rawValue) }

    func allow(_ agent: LocalAssistant) {
        allowed.insert(agent.rawValue)
        if remembers { UserDefaults.standard.set(allowed.sorted(), forKey: "taskAgents") }
    }

    func revoke() {
        allowed = []
        if remembers { UserDefaults.standard.removeObject(forKey: "taskAgents") }
        for task in active { stop(task.id) }
    }

    /// Opens the form with a folder and text from elsewhere. Unsent text is never replaced.
    func propose(folder: String?, goal: String = "") {
        selected = nil
        if let folder, folder != draft.folder { draft.folder = folder; draft.command = nil }
        if draft.goal.isEmpty { draft.goal = goal }
    }

    func start(command: String) {
        guard !demo, isAllowed(agent) else { return }
        var commands = UserDefaults.standard.dictionary(forKey: "taskCommands") as? [String: String] ?? [:]
        // Only a choice that differs from the detected one is worth keeping.
        if draft.command != nil { commands[draft.folder] = command }
        if remembers { UserDefaults.standard.set(commands, forKey: "taskCommands") }
        let task = AgentTask(folder: draft.folder, goal: draft.goal, agent: agent, command: command)
        tasks.insert(task, at: 0)
        keep(task)
        draft.goal = ""
        selected = task.id
        startNext()
    }

    /// A remote task must never replace a Mac draft, selection or saved check.
    func enqueue(_ plan: TelegramDesk.Plan) -> AgentTask? {
        guard !demo, isAllowed(plan.agent), mayRun(), active.count < 10, !plan.commit.isEmpty,
              (command(for: plan.folder) ?? plan.command) == plan.command else { return nil }
        var task = AgentTask(folder: plan.folder, goal: plan.goal, agent: plan.agent, command: plan.command)
        task.expectedCommit = plan.commit
        task.expectedBranch = plan.branch
        tasks.insert(task, at: 0)
        keep(task)
        startNext()
        return self[task.id]
    }

    /// Continues from the current result; without text it repeats a stopped or failed run.
    func resume(_ id: UUID, feedback: String) {
        guard !demo, let task = self[id], !task.isActive, !task.isOver, !busy.contains(id) else { return }
        guard isAllowed(task.agent) else { problem[id] = "Start agents again from a new task: the permission was withdrawn."; return }
        change(id) {
            $0.feedback = feedback
            $0.state = .queued
            $0.issue = nil
        }
        problem[id] = nil
        startNext()
    }

    func stop(_ id: UUID) {
        if let run = runs[id] {
            run.cancel()
            requests[id]?.cancel()
        } else if self[id]?.state == .queued {
            change(id) { $0.end("Stopped.") }
        }
    }

    func isStopping(_ id: UUID) -> Bool { runs[id]?.isCancelled == true }

    private func startNext() {
        while runs.count < Self.parallel, let next = tasks.last(where: { $0.state == .queued && runs[$0.id] == nil }) {
            change(next.id) { $0.state = .running; $0.started = Date(); $0.finished = nil }
            runs[next.id] = Task { [weak self] in await self?.run(next) }
        }
    }

    private func run(_ task: AgentTask) async {
        let id = task.id
        var issue: String?
        do {
            guard let binary = task.agent.executable() else { throw AgentProblem.missing(task.agent.rawValue) }
            let exists = FileManager.default.fileExists(atPath: files.root.appendingPathComponent(id.uuidString).path)
            let work = exists ? try TaskWorktree.resume(root: files.root, id: id)
                : try await TaskWorktree.create(root: files.root, id: id, source: task.folder, goal: task.goal,
                                                expectedCommit: task.expectedCommit, expectedBranch: task.expectedBranch)
            change(id) { $0.sourceBranch = work.branch }
            let plan = TaskAutomation(agent: task.agent, command: task.command, repairs: Self.repairs, instructions: task.feedback)
            try await plan.run(task: TaskHarness(work: work), authorize: { [weak self] in
                try await self?.authorize(task.agent)
            }, update: { [weak self] event in
                await self?.record(id, event)
            }, invoke: { [weak self] input, folder, reviewing in
                guard let self else { throw CancellationError() }
                return try await self.invoke(id, task.agent, binary, input, folder, reviewing)
            })
        } catch {
            issue = Task.isCancelled || error is CancellationError ? "Stopped." : error.localizedDescription
        }
        runs[id] = nil
        requests[id] = nil
        change(id) { $0.end(issue) }
        if let task = self[id], issue != "Stopped." { onFinish(task) }
        startNext()
    }

    private func record(_ id: UUID, _ event: TaskAutomation.Update) {
        change(id) { $0.record(event) }
        patches[id] = event.task.changes
    }

    private enum AgentProblem: LocalizedError {
        case missing(String), paused, timeout(String), exit(String, String)
        var errorDescription: String? {
            let ui = AppLanguage.current
            switch self {
            case .missing(let name): return ui.format("%@ was not found on this Mac.", name)
            case .paused: return ui.string("Network settings have paused agent requests.")
            case .timeout(let name): return ui.format("%@ did not finish within 30 minutes.", name)
            case .exit(let name, let detail): return detail.isEmpty ? ui.format("%@ stopped with an error. Check that it is signed in.", name)
                : ui.format("%@ stopped with an error:", name) + "\n" + detail
            }
        }
    }

    private func authorize(_ agent: LocalAssistant) throws {
        try Task.checkCancellation()
        guard isAllowed(agent) else { throw CancellationError() }
        guard mayRun() else { throw AgentProblem.paused }
    }

    private func invoke(_ id: UUID, _ agent: LocalAssistant, _ binary: String, _ input: String, _ folder: URL?, _ reviewing: Bool) async throws -> String {
        try authorize(agent)
        let job = CommandRunner.Request(input)
        requests[id] = job
        defer { requests[id] = nil }
        let environment = agent == .codex ? ["CODEX_HOME": codexHome()] : [:]
        let result = await CommandRunner.run(binary, folder == nil ? agent.arguments : agent.workspaceArguments(reviewing: reviewing),
                                             environment: environment, timeout: folder == nil ? 300 : 1800, request: job, workspace: folder)
        try Task.checkCancellation()
        guard let status = result.status else { throw AgentProblem.timeout(agent.rawValue) }
        let answer = String(decoding: result.output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard status == 0, !answer.isEmpty else {
            let detail = [result.error, result.output].map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty } ?? ""
            throw AgentProblem.exit(agent.rawValue, String(detail.suffix(400)))
        }
        return answer
    }

    // MARK: - Results

    subscript(id: UUID) -> AgentTask? { tasks.first { $0.id == id } }

    /// Reads the saved change after a restart. Results that describe another patch are dropped.
    func load(_ id: UUID) async {
        guard !demo, let task = self[id], patches[id] == nil, !task.isActive, !task.isOver, task.fingerprint != nil else { return }
        do {
            let harness = try await TaskHarness(work: TaskWorktree.resume(root: files.root, id: id))
            guard self[id]?.isActive == false else { return }
            patches[id] = harness.changes
            if harness.changes?.fingerprint != task.fingerprint {
                change(id) { $0.test = nil; $0.review = nil; $0.verdict = nil; $0.fingerprint = harness.changes?.fingerprint }
            }
        } catch { problem[id] = error.localizedDescription }
    }

    func markSeen(_ id: UUID) {
        guard self[id]?.needsUser == true else { return }
        change(id) { $0.seen = true }
    }

    func apply(_ id: UUID) {
        take(id) { work, changes, _ in try await work.apply(changes); return nil }
    }

    func saveBranch(_ id: UUID) {
        take(id) { work, changes, message in try await work.saveBranch(changes, message: message) }
    }

    private func take(_ id: UUID, _ action: @escaping @Sendable (TaskWorktree, ReviewSnapshot, String) async throws -> String?) {
        guard !demo, let task = self[id], task.state == .ready, let changes = patches[id], busy.insert(id).inserted else { return }
        problem[id] = nil
        let root = files.root
        Task {
            defer { busy.remove(id) }
            do {
                let work = try TaskWorktree.resume(root: root, id: id)
                let branch = try await action(work, changes, task.commitMessage)
                change(id) {
                    $0.savedBranch = branch
                    $0.state = branch == nil ? .applied : .branched
                    $0.seen = true
                }
                // The result is in the project now; the copy is only disk space.
                try? await Task.detached(priority: .utility) { try work.discard() }.value
            } catch { problem[id] = error.localizedDescription }
        }
    }

    /// Removes the record and the private copy. Applied files and saved branches stay in the project.
    func remove(_ id: UUID) {
        guard !demo, let task = self[id], !task.isActive, busy.insert(id).inserted else { return }
        let root = files.root
        Task {
            defer { busy.remove(id) }
            let path = root.appendingPathComponent(id.uuidString).path
            if FileManager.default.fileExists(atPath: path) {
                do { try await Task.detached(priority: .utility) { try TaskWorktree.resume(root: root, id: id).discard() }.value }
                catch { problem[id] = error.localizedDescription; return }
            }
            files.remove(id)
            tasks.removeAll { $0.id == id }
            patches[id] = nil
            problem[id] = nil
            if selected == id { selected = nil }
        }
    }

    func copyFolder(_ id: UUID) -> URL { files.root.appendingPathComponent(id.uuidString).appendingPathComponent("work") }

    private func change(_ id: UUID, _ action: (inout AgentTask) -> Void) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        action(&tasks[index])
        keep(tasks[index])
    }

    private func keep(_ task: AgentTask) {
        guard !demo else { return }
        do { try files.save(task) } catch { problem[task.id] = "This task could not be saved. It stays here until you quit." }
    }

    func show(demo tasks: [AgentTask], patches: [UUID: ReviewSnapshot] = [:], selected: UUID? = nil) {
        guard demo else { return }
        self.tasks = tasks
        self.patches = patches
        self.selected = selected
    }
}

extension TaskBoard {
    /// The same path as the window, without it: private copy, agent, check, review, branch.
    static func check(folder: String, agent name: String, goal: String) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("task-check-" + UUID().uuidString)
        let board = TaskBoard(demo: false, root: root, remembers: false)
        guard let agent = LocalAssistant(rawValue: name) else { print("Agents: " + LocalAssistant.allCases.map(\.rawValue).joined(separator: ", ")); exit(2) }
        Task {
            guard let project = await TaskProject.read(folder) else { print("Not a Git project."); exit(2) }
            board.agent = agent
            board.allow(agent)
            board.draft = Draft(folder: folder, goal: goal)
            board.start(command: project.checks.first ?? "")
            var shown = 0
            while let task = board.tasks.first, task.isActive {
                for step in task.steps.dropFirst(shown) { print("\(step.attempt) · " + step.description(in: .english)) }
                shown = task.steps.count
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
            guard let done = board.tasks.first else { exit(1) }
            for step in done.steps.dropFirst(shown) { print("\(step.attempt) · " + step.description(in: .english)) }
            print("State: \(done.state.rawValue), check: \(done.test?.outcome.rawValue ?? "none"), review: \(done.verdict?.rawValue ?? "none")")
            print("Summary: " + done.summary)
            if let test = done.test, !test.passed { print(test.log.suffix(1500)) }
            if let issue = done.issue { print("Issue: " + issue) }
            board.saveBranch(done.id)
            while board.busy.contains(done.id) { try? await Task.sleep(nanoseconds: 100_000_000) }
            print("Branch: " + (board[done.id]?.savedBranch ?? board.problem[done.id] ?? "none"))
            try? FileManager.default.removeItem(at: root)
            exit(board[done.id]?.savedBranch == nil ? 1 : 0)
        }
    }
}
