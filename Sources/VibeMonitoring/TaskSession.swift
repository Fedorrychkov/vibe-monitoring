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
    }
    @Published private(set) var task: TaskHarness?
    @Published private(set) var activity: String?
    @Published private(set) var owner: UUID?
    @Published private(set) var files = [String]()
    @Published private(set) var issue: String?
    @Published private(set) var failedReply: String?
    @Published private(set) var receipt: (product: UUID, message: String)?
    @Published private(set) var cancellable = false
    @Published var preview: Approval?
    @Published var step = Step.edit
    @Published var selected = Set<String>()
    @Published var feedback = ""
    @Published var decision = ""
    @Published var command = ""
    @Published var agent = LocalAssistant.codex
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
        if request != nil { stop() }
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

    func open(product: ProductBook, source: String? = nil, goal: String = "") {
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
            command = TaskHarness.suggestions(files).first ?? ""
            step = available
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

    func prepare() {
        guard let task, !busy, step.rawValue <= available.rawValue else { return }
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
            preview = Approval(step: step, text: text, agent: agent, binary: executable)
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
            switch approval.step {
            case .edit, .review:
                try await run.work.verify(run.changes)
                if approval.step == .edit {
                    let current = try await run.work.request(paths: selected, feedback: feedback)
                    guard current.utf8.elementsEqual(approval.text.utf8) else { throw TaskWorktree.Failure.stale }
                } else if run.review?.request != approval.text { throw TaskWorktree.Failure.stale }
                guard let binary = approval.binary, resolve(agent) == binary, agent == approval.agent,
                      store.control.localChat, store.vpn.mayPollServices, library.selected == book.id,
                      library.products.first(where: { $0.id == book.id })?.folders.contains(run.work.source) == true else {
                    issue = "Agent, product or network permission changed. Preview the request again."
                    return
                }
                let job = CommandRunner.Request(approval.text)
                request = job
                activity = "Waiting for \(agent.rawValue)…"
                cancellable = true
                let env = agent == .codex ? ["CODEX_HOME": NSString(string: store.codexHome).expandingTildeInPath] : [:]
                let result = await CommandRunner.run(binary, agent.arguments, environment: env, timeout: 180, request: job)
                request = nil
                cancellable = false
                try Task.checkCancellation()
                guard result.status == 0, result.output.count <= 64_000, let answer = String(data: result.output, encoding: .utf8),
                      !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    issue = "No complete reply within 3 minutes and 64 KB. Check your CLI login or reduce the task."
                    return
                }
                if approval.step == .edit {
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
                activity = "Testing a clean copy…"
                task?.invalidate()
                decision = ""
                cancellable = true
                try await run.check(command: approval.text, product: book)
                task = run
            case .accept:
                activity = "Checking the destination and staging…"
                let note = try await run.accept(product: book, decision: approval.text)
                let saved = library.update(book.id) { $0.notes.insert(note, at: 0) }
                var message = "Staged on \(run.work.branch). Inspect with git diff --cached. No commit was made."
                message += saved ? " Decision saved in Notes." : " Could not save the note."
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
