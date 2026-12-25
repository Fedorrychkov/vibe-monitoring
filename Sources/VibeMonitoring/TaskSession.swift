import Foundation
import Combine
import VibeMonitoringCore

/// Only one operation at a time, even when the user changes product or tab.
/// Worktrees survive quitting. Consent, logs and review decisions do not.
@MainActor
final class TaskSession: ObservableObject {
    enum Step: Int, CaseIterable {
        case edit, test, review, accept
        var title: String { ["Implement", "Test", "Review", "Accept"][rawValue] }
    }
    struct Approval: Identifiable {
        let id = UUID()
        let step: Step
        let text: String
        let agent: LocalAssistant
        let binary: String?
        let automation: TaskAutomation?
    }
    @Published private(set) var task: TaskHarness?
    @Published private(set) var activity: String?
    @Published private(set) var owner: UUID?
    @Published private(set) var files = [String]()
    @Published private(set) var issue: String?
    @Published private(set) var failedReply: String?
    @Published private(set) var receipt: (product: UUID, message: String)?
    @Published private(set) var cancellable = false
    @Published var automatic = true
    @Published var repairs = 2
    @Published private(set) var progress = [String]()
    @Published private(set) var summary = ""
    @Published private(set) var runningPlan = false
    @Published var preview: Approval?
    @Published var step = Step.edit
    @Published var selected = Set<String>()
    @Published var feedback = ""
    @Published var decision = ""
    @Published var command = ""
    @Published var agent = LocalAssistant.codex
    // A suggestion for this launch only. Every run still previews the command.
    private var acceptedChecks = [String: String]()
    private var operation: Task<Void, Never>?
    private var request: CommandRunner.Request?
    private let resolve: (LocalAssistant) -> String?
    let root: URL

    init(root: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/VibeMonitoring/Harness"),
         resolve: @escaping (LocalAssistant) -> String? = { $0.executable() }) {
        self.root = root
        self.resolve = resolve
    }

    var busy: Bool { activity != nil }
    var available: Step {
        guard let task, task.changes != nil else { return .edit }
        guard task.test?.passed == true else { return .test }
        return task.ready ? .accept : .review
    }

    func exists(_ id: UUID) -> Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent(id.uuidString).path)
    }

    func disableAgents() {
        if preview?.binary != nil { preview = nil }
        if request != nil || runningPlan { stop() }
    }

    func stop() {
        guard cancellable else { return }
        operation?.cancel()
        request?.cancel()
        cancellable = false
        activity = "Stopping…"
    }

    private func start(_ label: String, product: UUID, work: @escaping @MainActor () async throws -> Void) {
        guard !busy, owner == nil || owner == product else { return }
        owner = product
        issue = nil
        failedReply = nil
        activity = label
        operation = Task {
            defer {
                request = nil
                activity = nil
                operation = nil
                runningPlan = false
                cancellable = false
                if task == nil { owner = nil }
            }
            do { try await work() }
            catch {
                issue = Task.isCancelled ? (step == .test ? "Tests stopped. Run again to continue." :
                    "Stopped. The request may already have used your plan.") : error.localizedDescription
            }
        }
    }

    func open(product: ProductBook, source: String? = nil, goal: String = "", previewRun: Bool = false) {
        guard task == nil else { return }
        start(source == nil ? "Restoring task…" : "Preparing a private checkout…", product: product.id) { [self] in
            receipt = nil
            let work: TaskWorktree
            if let source {
                guard product.folders.contains(source), goal.utf8.count <= 8000, !goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                else { throw TaskWorktree.Failure.root }
                work = try await TaskWorktree.create(root: root, product: product.id, source: source, goal: goal)
            } else {
                work = try TaskWorktree.resume(root: root, product: product.id)
            }
            task = try await TaskHarness(work: work)
            files = try await work.files()
            command = acceptedChecks[work.source] ?? TaskHarness.suggestions(files).first ?? ""
            step = available
            if previewRun, automatic, !command.isEmpty, let task { preparePlan(task) }
        }
    }

    private func clear() {
        task = nil
        owner = nil
        selected = []
        files = []
        preview = nil
        decision = ""
        feedback = ""
        command = ""
        progress = []
        summary = ""
        issue = nil
        failedReply = nil
        step = .edit
    }

    func park() {
        guard !busy else { return }
        clear()
    }

    func discard(product: UUID) {
        start("Removing the private checkout…", product: product) { [self] in
            // A stale or externally edited checkout can fail the snapshot
            // check on resume. Still require its original ownership record.
            let work = try task?.work ?? TaskWorktree.resume(root: root, product: product)
            guard work.product == product else { throw TaskWorktree.Failure.storage }
            try await Task.detached(priority: .utility) { try work.discard() }.value
            clear()
        }
    }

    private func preparePlan(_ run: TaskHarness) {
        guard let binary = resolve(agent) else {
            issue = "Could not find \(agent.rawValue). Select another agent or check Dev Doctor."
            return
        }
        let plan = TaskAutomation(agent: agent, command: command, repairs: repairs, instructions: feedback)
        let text = plan.prompt(goal: run.work.goal)
        guard text.utf8.count <= 48_000 else { issue = "Shorten the instructions to fit the 48 KB prompt."; return }
        guard !plan.command.isEmpty, plan.command.utf8.count <= 1024 else { issue = "Enter one test command up to 1 KB."; return }
        preview = Approval(step: .edit, text: text, agent: agent, binary: binary, automation: plan)
    }

    private func authorize(_ approval: Approval, store: MonitorStore, product: UUID) throws {
        try Task.checkCancellation()
        guard !store.isDemo, store.control.localChat, store.vpn.mayPollServices, let work = task?.work,
              work.product == product, let binary = approval.binary, resolve(approval.agent) == binary,
              store.workspace.library.products.first(where: { $0.id == product })?.folders.contains(work.source) == true
        else { throw AgentFailure.permission }
    }

    private enum AgentFailure: String, LocalizedError {
        case permission = "The CLI, folder link or permission changed. Check chat and network settings before continuing."
        case cli = "The CLI exited without a complete answer. Check your login and update the CLI if needed."
        case timeout = "The CLI could not start or exceeded its time limit."
        var errorDescription: String? { rawValue }
    }

    private func invoke(_ input: String, directory: URL?, reviewing: Bool, approval: Approval,
                        store: MonitorStore, product: UUID) async throws -> String {
        try authorize(approval, store: store, product: product)
        guard let binary = approval.binary else { throw AgentFailure.permission }
        let job = CommandRunner.Request(input)
        request = job
        defer { request = nil }
        let provider = approval.agent
        let env = provider == .codex ? ["CODEX_HOME": NSString(string: store.codexHome).expandingTildeInPath] : [:]
        let args = directory == nil ? provider.arguments : provider.workspaceArguments(reviewing: reviewing)
        let result = await CommandRunner.run(binary, args, environment: env, timeout: directory == nil ? 180 : 900,
                                             request: job, workspace: directory)
        try authorize(approval, store: store, product: product)
        guard result.status != nil else { throw AgentFailure.timeout }
        guard result.status == 0, result.output.count < 1_000_000,
              let answer = String(data: result.output, encoding: .utf8),
              !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw AgentFailure.cli }
        return answer
    }

    private func show(_ event: TaskAutomation.Update) {
        task = event.task
        let ui = AppLanguage.current
        let description = event.description(in: ui)
        progress.append(ui.format("Attempt %lld · %@", event.attempt, description))
        activity = description
        if !event.summary.isEmpty { summary = String(event.summary.prefix(5000)) }
        switch event.phase {
        case .coding: step = .edit
        case .testing: step = .test
        case .reviewing: step = .review
        case .finished:
            step = available
            if event.task.ready {
                decision = ui.format("Accepted after local tests and %@ review.", agent.rawValue)
                feedback = ""
            }
        }
    }

    func prepare() {
        guard let task, !busy, step.rawValue <= available.rawValue else { return }
        if step == .edit && automatic { issue = nil; preparePlan(task); return }
        let step = step
        let agent = agent
        start("Checking the task…", product: task.work.product) { [self] in
            let text: String
            switch step {
            case .edit: text = try await task.work.request(paths: selected, feedback: feedback)
            case .review: text = task.review?.request ?? ""
            case .test: text = command
            case .accept: text = decision
            }
            guard !text.isEmpty, text.utf8.count <= 64_000 else { throw TaskWorktree.Failure.limit }
            let needsAgent = step == .edit || step == .review
            let executable = needsAgent ? resolve(agent) : nil
            if needsAgent && executable == nil {
                issue = "Could not find \(agent.rawValue). Select another agent or check Dev Doctor."
                return
            }
            preview = Approval(step: step, text: text, agent: agent, binary: executable, automation: nil)
        }
    }

    func confirm(_ approval: Approval, store: MonitorStore) {
        let library = store.workspace.library
        guard !busy, !store.isDemo, approval.id == preview?.id, approval.step == step, var run = task,
              library.selected == run.work.product,
              let book = library.products.first(where: { $0.id == run.work.product }),
              book.folders.contains(run.work.source) else { preview = nil; return }
        preview = nil
        start("Verifying the snapshot…", product: book.id) { [self] in
            if let plan = approval.automation {
                runningPlan = true
                cancellable = true
                decision = ""
                summary = ""
                progress = []
                let id = book.id
                try await plan.run(task: run, product: book, authorize: { [self] in
                    try await authorize(approval, store: store, product: id)
                }, update: { [self] event in await show(event) }, invoke: { [self] input, folder, reviewing in
                    try await invoke(input, directory: folder, reviewing: reviewing, approval: approval, store: store, product: id)
                })
                cancellable = false
                if let task { files = try await task.work.files() }
                return
            }
            switch approval.step {
            case .edit, .review:
                try await run.work.verify(run.changes)
                if approval.step == .edit {
                    let current = try await run.work.request(paths: selected, feedback: feedback)
                    guard current.utf8.elementsEqual(approval.text.utf8) else { throw TaskWorktree.Failure.stale }
                } else if run.review?.request != approval.text { throw TaskWorktree.Failure.stale }
                guard library.selected == book.id else { throw AgentFailure.permission }
                activity = "Waiting for \(agent.rawValue)…"
                cancellable = true
                let answer: String
                if approval.step == .review, let review = run.review {
                    answer = try await review.invokeReviewer { [self] text, folder, reviewing in
                        try await self.invoke(text, directory: folder, reviewing: reviewing, approval: approval, store: store, product: book.id)
                    }
                } else {
                    answer = try await invoke(approval.text, directory: nil, reviewing: false,
                                              approval: approval, store: store, product: book.id)
                }
                cancellable = false
                try Task.checkCancellation()
                if approval.step == .edit {
                    progress = []
                    summary = ""
                    activity = "Validating the proposed patch…"
                    task?.invalidate()
                    decision = ""
                    do { try await run.implement(answer, paths: selected) }
                    catch { failedReply = answer; throw error }
                    task = run
                    step = .test
                    feedback = ""
                    files = try await run.work.files()
                } else {
                    try await run.recordReview(answer, agent: agent, request: approval.text)
                    task = run
                    decision = ""
                }
            case .test:
                progress = []
                activity = "Testing a clean copy…"
                task?.invalidate()
                decision = ""
                cancellable = true
                try await run.check(command: approval.text, product: book)
                task = run
            case .accept:
                activity = "Checking the destination and staging…"
                let note = try await run.accept(product: book, decision: approval.text)
                acceptedChecks[run.work.source] = run.test?.command
                let saved = library.update(book.id) { $0.notes.insert(note, at: 0) }
                let ui = AppLanguage.current
                var message = ui.format("Staged on %@. Inspect with git diff --cached. No commit was made.", run.work.branch)
                message += ui.string(saved ? " Decision saved in Notes." : " Could not save the note.")
                do {
                    try await run.work.verify(run.changes)
                    try await Task.detached(priority: .utility) { [work = run.work] in try work.discard() }.value
                }
                catch { message += " The private copy remains in \(run.work.directory.path)." }
                clear()
                receipt = (book.id, message)
            }
        }
    }
}
