import Foundation

public struct TelegramPage: Sendable {
    public struct Button: Sendable {
        public let title: String
        public let key: String
    }
    public let text: String
    public var rows: [[Button]] = []
    var live: TelegramLiveCard?
    fileprivate var reply: TelegramDesk.Target?
    public init(_ text: String) {
        self.text = text.utf16.count > 4000 ? String(decoding: text.utf16.prefix(3999), as: UTF16.self) + "…" : text
    }
}

/// A chat never supplies a folder, thread ID, command or permission. Buttons refer to short-lived local choices.
/// Rendering and deciding are synchronous. The host checks the current connection again after any awaited read.
@MainActor
public final class TelegramDesk {
    public struct Context {
        public var folders: [String] = []
        public var sessions: [CodexSession] = []
        public var tasks: [AgentTask] = []
        // Only sessions and tasks in the explicit selection can ever be action targets.
        // Extra projects participate in lists and counts, never in action lookups.
        fileprivate var statusSessions: [CodexSession] = []
        fileprivate var statusTasks: [AgentTask] = []
        fileprivate var showAllStatuses = false
        fileprivate var visibleSessions: [CodexSession] { sessions + statusSessions }
        fileprivate var visibleTasks: [AgentTask] { tasks + statusTasks }

        public mutating func setProjects(_ selected: Set<String>, allStatuses: Bool,
                                         sessions observed: [CodexSession], tasks known: [AgentTask]) {
            folders = selected.sorted()
            showAllStatuses = allStatuses
            sessions = []
            tasks = []
            statusSessions = []
            statusTasks = []
            for s in observed {
                guard let path = s.projectPath, Self.isProject(path) else { continue }
                if selected.contains(path) { sessions.append(s) }
                else if allStatuses { statusSessions.append(s) }
            }
            for t in known where Self.isProject(t.folder) {
                if selected.contains(t.folder) { tasks.append(t) }
                else if allStatuses { statusTasks.append(t) }
            }
        }

        fileprivate var paths: [String] {
            Set(folders + statusSessions.compactMap(\.projectPath) + statusTasks.map(\.folder)).sorted()
        }

        public static func isProject(_ path: String) -> Bool { path.hasPrefix("/") && path != "/" }

        public var agents: [LocalAssistant] = []
        public var details = false
        public var replies = false
        public var manage = false
        public var branch = false
        public var patches = false
        public var voice = false
        public init() {}
    }
    public struct Plan: Sendable {
        public let folder: String
        public let agent: LocalAssistant
        public let goal: String
        public let command: String
        public let branch: String
        public let commit: String
        public init(folder: String, agent: LocalAssistant, goal: String, command: String, branch: String, commit: String) {
            self.folder = folder; self.agent = agent; self.goal = goal; self.command = command
            self.branch = branch; self.commit = commit
        }
    }
    public enum Output {
        case show(TelegramPage)
        case prepare(String, LocalAssistant, String)
        case start(Plan)
        case result(CodexSession)
        case patch(AgentTask)
        case queue(CodexSession, String)
        case stop(UUID), resume(UUID, String), save(UUID)
    }
    fileprivate enum Target: Sendable {
        case thread(String, String)
        case feedback(UUID)
        case new(String, LocalAssistant)
    }
    private enum Change {
        case start(Plan), send(String, String, String)
        case stop(AgentTask), resume(AgentTask, String), save(AgentTask)
    }
    private enum Content {
        case thread(String, String), task(UUID, String, diff: Bool)
        func allowed(_ c: Context) -> Bool {
            guard c.details else { return false }
            switch self {
            case .thread(let id, let path):
                return c.sessions.contains { $0.identity == id && $0.projectPath == path }
            case .task(let id, let path, let diff):
                return (!diff || c.patches) && c.tasks.contains { $0.id == id && $0.folder == path }
            }
        }
    }
    private enum Action {
        case home, agents(Int), tasks(Int), projects(Int), choose(String), session(String), task(UUID)
        case watch(TelegramWatch), unwatch(UUID), report(UUID)
        case switcher(Int, String), select(String?), results(Int), help
        case read(String), write(Target), review(Change), confirm(Change), more(String, Target?, Content)
        case patch(AgentTask), append(String, Target?)
    }
    private var buttons: [String: (Date, Action)] = [:]
    private var replies: [Int64: (Date, Target)] = [:]
    private var target: (Date, Target)?
    private var feed = TelegramLiveFeed()
    private var focus: String?
    private var draft: String?
    private var prefix = ""
    private var expires = Date.distantPast
    private let now: () -> Date
    private var ui: AppLanguage { .current }
    private func tr(_ key: String) -> String { ui.string(key) }
    public init(now: @escaping () -> Date = Date.init) { self.now = now }

    private func prune() {
        let date = now()
        buttons = buttons.filter { $0.value.0 > date }
        replies = replies.filter { $0.value.0 > date }
        if expires <= date { draft = nil; prefix = "" }
        if let target, target.0 <= date { self.target = nil }
    }
    private func clear() {
        draft = nil; target = nil; prefix = ""
        buttons = buttons.filter {
            switch $0.value.1 {
            case .confirm, .append: return false
            default: return true
            }
        }
    }
    private func button(_ title: String, _ action: Action) -> TelegramPage.Button {
        if buttons.count >= 512, let first = buttons.min(by: { $0.value.0 < $1.value.0 }) { buttons[first.key] = nil }
        let key = UUID().uuidString
        let ttl: TimeInterval
        switch action {
        case .confirm: ttl = 120
        case .more, .review, .append: ttl = 300
        default: ttl = 3600
        }
        buttons[key] = (now().addingTimeInterval(ttl), action)
        return .init(title: String(title.prefix(60)), key: key)
    }
    public func sent(_ page: TelegramPage, id: Int64) {
        feed.register(page, id: id)
        guard let reply = page.reply else { return }
        prune()
        if replies.count >= 128, let oldest = replies.keys.min() { replies[oldest] = nil }
        replies[id] = (now().addingTimeInterval(3600), reply)
    }
    public func notice(_ text: String) -> TelegramPage {
        var page = TelegramPage(text)
        page.rows = [[button(tr("Main menu"), .home)]]
        return page
    }
    private func status(_ session: CodexSession) -> String {
        label(session) + "\n" + tr(session.attention?.title ?? session.phase.title)
    }
    private func status(_ task: AgentTask) -> String { label(task) + "\n" + checks(task) }

    public func alert(session: CodexSession, canReply: Bool) -> TelegramPage {
        prune()
        var page = TelegramPage(status(session))
        page.rows = [[button(tr("Open session"), .session(session.identity))]]
        if canReply, session.agent == .codex, let folder = session.projectPath { page.reply = .thread(session.identity, folder) }
        return page
    }
    public func alert(task: AgentTask, canReply: Bool, canRead: Bool = false) -> TelegramPage {
        prune()
        var page = TelegramPage(status(task))
        page.rows = taskLinks(task.id, report: canRead && !task.isActive)
        if canReply, !task.isOver && !task.isActive { page.reply = .feedback(task.id) }
        return page
    }
    private func taskLinks(_ id: UUID, report: Bool) -> [[TelegramPage.Button]] {
        var links = [[button(tr("Open task"), .task(id))]]
        if report { links.append([button(tr("Result and review"), .report(id))]) }
        return links
    }

    private func project(_ path: String, _ c: Context) -> String {
        let name = (path as NSString).lastPathComponent
        let same = c.paths.filter { ($0 as NSString).lastPathComponent == name }
        guard same.count > 1, let index = same.firstIndex(of: path) else { return name }
        if !c.folders.contains(path) { return name + " · #" + String(index + 1) }
        return name + " · #" + String(index + 1) + " · " + ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
    }

    private func label(_ session: CodexSession) -> String {
        "\(session.projectName.prefix(25)) · \(session.agent.title) · \(session.id.suffix(6))"
    }
    private func label(_ task: AgentTask) -> String {
        "\(task.project.prefix(25)) · \(task.agent.rawValue) · \(task.id.uuidString.prefix(6)) · " + tr(state(task))
    }
    private func state(_ task: AgentTask) -> String {
        switch task.state {
        case .queued: return "Queued"
        case .running: return "Running"
        case .ready: return task.issue == nil ? "Ready for you" : "Stopped with changes"
        case .failed: return "No result"
        case .applied: return "Applied"
        case .branched: return "Branch saved"
        }
    }
    private func checks(_ task: AgentTask) -> String {
        let check: String
        switch task.test?.outcome {
        case .passed: check = "Checks passed"
        case .failed: check = "Checks failed"
        case .blocked: check = "Checks blocked"
        case .timedOut: check = "Checks timed out"
        case .failedBefore: check = "Already failed before this change"
        case nil: check = "No check result"
        }
        let review: String
        switch task.verdict {
        case .clear: review = "Review passed"
        case .changes: review = "Changes requested"
        case .unclear: review = "Review inconclusive"
        case nil: review = "No review yet"
        }
        return tr(check) + " · " + tr(review)
    }

    private func title(_ c: Context) -> String {
        focus.map { project($0, c) } ?? tr("All projects")
    }

    private func newTask(_ c: Context) -> Action? {
        guard c.manage, !c.folders.isEmpty else { return nil }
        guard let focus else { return .projects(0) }
        return c.folders.contains(focus) ? .choose(focus) : nil
    }

    public func home(_ c: Context) -> TelegramPage {
        let sessions = c.visibleSessions.filter { focus == nil || $0.projectPath == focus }
        let tasks = c.visibleTasks.filter { focus == nil || $0.folder == focus }
        let count = sessions.filter { $0.displayPhase() == .running }.count
        let waiting = sessions.filter { $0.displayPhase() == .attention }.count
        var lines = ["VibeMonitoring · " + title(c),
                     ui.format("%lld active sessions · %lld need you", count, waiting),
                     ui.format("%lld tasks running or queued · %lld to review", tasks.filter(\.isActive).count, tasks.filter(\.needsUser).count)]
        if let focus, !c.folders.contains(focus) {
            lines.append(tr("Status only. For more access, select this project in Telegram settings on your Mac."))
        } else if c.paths.isEmpty {
            lines.append(tr("Select projects in Telegram settings on your Mac."))
        } else if focus == nil && c.showAllStatuses {
            lines.append(tr("All project statuses. Details and actions are limited to selected projects."))
        }
        if c.voice { lines.append(tr("Say “show progress” or dictate a draft.")) }
        var page = TelegramPage(lines.joined(separator: "\n"))
        page.rows = [[button(tr("Sessions"), .agents(0)), button(tr("Tasks"), .tasks(0))],
                     [button(tr("Live progress"), .watch(.board(focus))), button(tr("Results"), .results(0))],
                     [button(tr("Projects"), .switcher(0, "")), button(tr("Refresh"), .home)]]
        if let action = newTask(c) { page.rows.append([button(tr("＋ New task"), action)]) }
        page.rows.append([button(tr("How to use the bot"), .help)])
        return page
    }

    private func projects(_ c: Context, start: Int, search: String) -> Output {
        let query = search.lowercased().filter { $0.isLetter || $0.isNumber }
        let paths = c.paths.filter { path in
            let name = (path as NSString).lastPathComponent
            return search.isEmpty || name.localizedCaseInsensitiveContains(search) ||
                (!query.isEmpty && name.lowercased().filter { $0.isLetter || $0.isNumber }.contains(query))
        }
        var page = notice(tr("Projects") + " · \(paths.count)\n" + tr("Search with /projects name. Counts show sessions. ▶ active tasks · ◌ status only."))
        var rows = [[button(tr("All projects"), .select(nil))]]
        for path in paths.dropFirst(start).prefix(7) {
            let count = c.visibleSessions.filter { $0.projectPath == path }.count
            let active = c.visibleTasks.filter { $0.folder == path && $0.isActive }.count
            let name = (focus == path ? "✓ " : "") + project(path, c)
            let badge = c.folders.contains(path) ? "" : " ◌"
            rows.append([button(name + badge + " · \(count)" + (active > 0 ? " · ▶ \(active)" : ""), .select(path))])
        }
        var nav = [TelegramPage.Button]()
        if start > 0 { nav.append(button(tr("Previous"), .switcher(max(0, start - 7), search))) }
        if start + 7 < paths.count { nav.append(button(tr("Next"), .switcher(start + 7, search))) }
        if !nav.isEmpty { rows.append(nav) }
        page.rows.insert(contentsOf: rows, at: 0)
        return .show(page)
    }

    private func shortened(_ text: String, to limit: Int) -> String {
        text.count <= limit ? text : String(text.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    private func taskCaption(_ task: AgentTask, _ c: Context) -> String {
        let id = String(task.id.uuidString.prefix(6))
        let status = tr(state(task))
        let name = c.details && c.folders.contains(task.folder) ? task.title : ""
        let project = focus == nil || name.isEmpty ? shortened(task.project, to: 14) : nil
        let prefix = [id, status, project].compactMap { $0 }.joined(separator: " · ")
        let room = 60 - prefix.count - 3
        guard room > 4 else { return prefix }
        return prefix + " · " + shortened(name.isEmpty ? task.agent.rawValue : name, to: room)
    }

    private func results(_ c: Context, start: Int) -> Output {
        var items: [(date: Date, title: String, action: Action)] = []
        for t in c.visibleTasks where !t.isActive && (focus == nil || t.folder == focus) {
            let action: Action = c.details && c.folders.contains(t.folder) ? .report(t.id) : .task(t.id)
            items.append((t.finished ?? t.created, taskCaption(t, c), action))
        }
        for s in c.visibleSessions where (focus == nil || s.projectPath == focus) && [.completed, .interrupted].contains(s.phase) {
            items.append((s.statusTimestamp ?? s.lastActivity ?? .distantPast, label(s) + " · " + tr(s.phase.title), .session(s.identity)))
        }
        items.sort { $0.date > $1.date }
        return listPage(tr("Results") + " · " + title(c), items, start, Action.results, c, empty: "No results yet") { button($0.title, $0.action) }
    }

    // Only standalone navigation phrases can be spoken. Replies, edits and appended audio stay literal.
    private func spoken(_ value: String) -> String? {
        let words = value.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
        for pattern in ["найди проект ", "открой проект ", "find project ", "open project "] where words.hasPrefix(pattern) {
            return "/projects " + String(words.dropFirst(pattern.count))
        }
        switch words {
        case "покажи прогресс", "ход работы", "show progress", "live progress": return "/live"
        case "покажи результаты", "show results": return "/results"
        case "покажи проекты", "сменить проект", "show projects", "switch project": return "/projects"
        case "покажи задачи", "show tasks": return "/tasks"
        case "покажи сессии", "show sessions": return "/agents"
        case "главное меню", "покажи статус", "main menu", "show status": return "/status"
        default: return nil
        }
    }

    private var expired: Output { .show(notice(tr("This choice expired or access changed. Open the menu again."))) }
    public func tap(_ key: String, _ c: Context) -> Output {
        prune()
        guard let action = buttons[key]?.1 else { return expired }
        return route(action, c)
    }

    public func input(_ raw: String, reply: Int64?, dictated: Bool = false, context c: Context) -> Output {
        prune()
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if dictated, c.voice, reply == nil, target == nil, draft == nil, prefix.isEmpty,
           let command = spoken(value) {
            return input(command, reply: nil, context: c)
        }
        if !dictated && value.hasPrefix("/") {
            clear()
            if value.hasPrefix("/projects ") {
                return projects(c, start: 0, search: String(value.dropFirst(10).prefix(100)).trimmingCharacters(in: .whitespaces))
            }
            switch value {
            case "/start", "/status", "/menu", "/cancel": return .show(home(c))
            case "/help", "/voice": return route(.help, c)
            case "/projects": return projects(c, start: 0, search: "")
            case "/all": return route(.select(nil), c)
            case "/results": return results(c, start: 0)
            case "/live": return route(.watch(.board(focus)), c)
            case "/agents", "/sessions": return route(.agents(0), c)
            case "/tasks": return route(.tasks(0), c)
            case "/new":
                guard let action = newTask(c) else { return .show(notice(tr("Select a project with task access on the Mac."))) }
                return route(action, c)
            default: return route(.help, c)
            }
        }
        if reply == nil && !prefix.isEmpty && !value.isEmpty { value = prefix + "\n" + value }
        guard !value.isEmpty, value.utf16.count <= 2800, value.utf8.count <= 8000, !value.contains("\0") else {
            clear()
            return .show(notice(tr("Send shorter text or a voice message. Nothing was sent to an agent.")))
        }
        let destination = reply.flatMap { replies[$0]?.1 } ?? (reply == nil ? target?.1 : nil)
        clear()
        if reply != nil && destination == nil { return expired }
        if let destination { return preview(value, destination, c) }
        return draftMenu(value, c)
    }

    private func draftMenu(_ value: String, _ c: Context) -> Output {
        draft = value; expires = now().addingTimeInterval(300)
        var page = notice(title(c) + "\n" + tr("Draft · choose where to send it") + "\n\n" + value)
        page.rows = [[button(tr("Sessions"), .agents(0)), button(tr("Tasks"), .tasks(0))]]
        if let action = newTask(c) { page.rows.append([button(tr("＋ New task"), action)]) }
        page.rows.append([button(tr("Projects"), .switcher(0, ""))])
        page.rows.append([button(tr("Add more"), .append(value, nil)), button(tr("Cancel"), .home)])
        return .show(page)
    }

    private func preview(_ value: String, _ dest: Target, _ c: Context) -> Output {
        target = (now().addingTimeInterval(300), dest)
        switch dest {
        case .new(let path, let agent):
            guard c.manage, c.agents.contains(agent), c.folders.contains(path) else { return expired }
            return .prepare(path, agent, value)
        case .thread(let id, let path):
            guard c.replies, let s = c.sessions.first(where: { $0.identity == id && $0.projectPath == path && $0.agent == .codex }) else { return expired }
            return confirm(label(s) + "\n" + tr("Send to the existing Codex thread with its current permissions?") + "\n\n" + value,
                           .send(id, path, value), edit: dest)
        case .feedback(let id):
            guard c.manage, let t = c.tasks.first(where: { $0.id == id }), c.agents.contains(t.agent), !t.isActive, !t.isOver else { return expired }
            return confirm(label(t) + "\n" + tr("Continue in the same private copy?") + "\n\n" + value, .resume(t, value), edit: dest)
        }
    }
    public func prepared(_ plan: Plan, context c: Context) -> Output {
        let title = "\(project(plan.folder, c)) · \(plan.agent.rawValue)\n" +
            "\(plan.branch.prefix(80)) · \(plan.commit.prefix(8))\n" + tr("Private copy of the last commit. Local edits stay out.") + "\n" +
            (plan.command.isEmpty ? tr("No automatic checks") : tr("Check") + " · " + String(plan.command.prefix(180)))
        return confirm(title + "\n\n" + plan.goal, .start(plan), edit: .new(plan.folder, plan.agent))
    }
    private func confirm(_ text: String, _ change: Change, edit: Target? = nil) -> Output {
        clear()
        if let edit { target = (now().addingTimeInterval(300), edit) }
        guard text.utf16.count < 3900 else { return expired }
        var page = TelegramPage(text)
        page.rows = [[button(tr("Confirm"), .confirm(change)), button(tr("Cancel"), .home)]]
        if let edit {
            let text: String
            switch change {
            case .start(let plan): text = plan.goal
            case .send(_, _, let message), .resume(_, let message): text = message
            default: return expired
            }
            page.rows.append([button(tr("Add more"), .append(text, edit)), button(tr("Replace text"), .write(edit))])
            page.reply = edit
        }
        return .show(page)
    }
    private func stage(_ task: AgentTask) -> String? {
        guard task.state == .running, let step = task.steps.last, step.date >= (task.started ?? task.created) else {
            return nil
        }
        let name: String
        switch step.phase {
        case "coding": name = step.attempt > 1 ? "Fixing what the check found" : "Reading and editing the code"
        case "testing": name = "Check"
        case "reviewing": name = "Review"
        default: name = "Finishing"
        }
        // Step arguments can include arbitrary project commands or output.
        return tr(name) + " · " + ui.format("Attempt %lld", step.attempt)
    }

    private func liveText(_ watch: TelegramWatch, _ c: Context, fromTelegramDraft: Bool) -> (String, Bool)? {
        switch watch {
        case .task(let id):
            guard let task = c.visibleTasks.first(where: { $0.id == id }) else { return nil }
            // Only echo a draft the owner already sent in this chat. Local goals stay off live cards.
            let echo = fromTelegramDraft && c.details && c.folders.contains(task.folder)
            let lines = [label(task), echo ? shortened(task.title, to: 90) : nil, stage(task), checks(task)]
            return (lines.compactMap { $0 }.joined(separator: "\n"), !task.isActive)
        case .session(let id):
            guard let session = c.visibleSessions.first(where: { $0.identity == id }) else { return nil }
            let phase = session.displayPhase()
            let detail = phase == .attention ? session.attention?.title : nil
            let time = session.lastActivity.map { " · " + $0.formatted(date: .omitted, time: .shortened) } ?? ""
            return (label(session) + "\n" + tr(detail ?? phase.title) + time, [.completed, .interrupted].contains(phase))
        case .board(let path):
            guard path == nil || c.paths.contains(where: { $0 == path }) else { return nil }
            let tasks = c.visibleTasks.filter { (path == nil || $0.folder == path) && ($0.isActive || $0.needsUser) }
            let sessions = c.visibleSessions.filter {
                (path == nil || $0.projectPath == path) && [.running, .attention].contains($0.displayPhase())
            }.sorted { $0.displayPhase() == .attention && $1.displayPhase() != .attention }
            var lines = [path.map { project($0, c) } ?? tr("All projects")]
            for task in tasks.sorted(by: { $0.isActive && !$1.isActive }).prefix(6) {
                let detail = task.isActive ? stage(task) : checks(task)
                lines.append([label(task), detail].compactMap { $0 }.joined(separator: "\n"))
            }
            for session in sessions.prefix(6) {
                lines.append(label(session) + " · " + tr(session.displayPhase().title))
            }
            if lines.count == 1 { lines.append(tr("No active agents or pending tasks. Open Results for history.")) }
            let more = max(0, sessions.count - 6) + max(0, tasks.count - 6)
            if more > 0 { lines.append(ui.format("More items · %lld", more)) }
            return (lines.joined(separator: "\n\n"), false)
        }
    }

    private func liveCard(_ watch: TelegramWatch, _ c: Context, fromTelegramDraft: Bool = false) -> TelegramPage? {
        guard let (body, finished) = liveText(watch, c, fromTelegramDraft: fromTelegramDraft) else { return nil }
        let card = TelegramLiveCard(token: UUID(), watch: watch, until: now().addingTimeInterval(3300),
                                    fromTelegramDraft: fromTelegramDraft)
        var page = TelegramPage(body + (finished ? "" : "\n\n" + tr("Live updates for up to 55 minutes.")))
        switch watch {
        case .board(let path): page.rows = [[button(tr("Open dashboard"), .select(path))]]
        case .task(let id):
            page.rows = taskLinks(id, report: finished && c.details && c.tasks.contains { $0.id == id })
        case .session(let id):
            page.rows = [[button(tr("Open session"), .session(id))]]
            if c.replies, let s = c.sessions.first(where: { $0.identity == id && $0.agent == .codex }), let path = s.projectPath {
                page.reply = .thread(id, path)
            }
        }
        if !finished {
            page.live = card
            page.rows.append([button(tr("Stop updates"), .unwatch(card.token))])
        }
        return page
    }

    public func queueReceipt(_ message: String, session: CodexSession, context c: Context) -> TelegramPage {
        var page = notice(label(session) + "\n" + message)
        page.rows.insert([button(tr("Open session"), .session(session.identity)),
                          button(tr("Live progress"), .watch(.session(session.identity)))], at: 0)
        if c.replies, let folder = session.projectPath { page.reply = .thread(session.identity, folder) }
        return page
    }

    public func started(_ task: AgentTask, context c: Context, fromTelegramDraft: Bool = false) -> TelegramPage {
        liveCard(.task(task.id), c, fromTelegramDraft: fromTelegramDraft) ?? notice(tr("Task unavailable or changed. Check Tasks on the Mac."))
    }

    public var hasLiveCards: Bool { !feed.entries.isEmpty }

    public func nextEdit(_ c: Context, excluding sent: Set<Int64> = []) -> TelegramEdit? {
        // Finish a task's own card before the more general dashboards.
        let entries = feed.entries.sorted { lhs, rhs in
            if case .board = lhs.card.watch { return false }
            if case .board = rhs.card.watch { return true }
            return false
        }
        for entry in entries where !sent.contains(entry.id) {
            let state = liveText(entry.card.watch, c, fromTelegramDraft: entry.card.fromTelegramDraft)
            let expired = entry.card.until <= now()
            let finished = expired || (state?.1 ?? true)
            let body = state?.0 ?? tr("This choice expired or access changed. Open the menu again.")
            let suffix = expired ? tr("Live updates ended. Open /live to refresh.") : finished ? "" : tr("Live updates for up to 55 minutes.")
            var page = TelegramPage(body + (suffix.isEmpty ? "" : "\n\n" + suffix))
            guard page.text != entry.text || finished else { continue }
            if finished, !expired, case .task(let id) = entry.card.watch, c.details,
               c.tasks.contains(where: { $0.id == id }) {
                page.rows = taskLinks(id, report: true)
            } else {
                page.rows = finished ? Array(entry.rows.prefix(1)) : entry.rows
            }
            return TelegramEdit(id: entry.id, page: page, token: entry.card.token, finished: finished)
        }
        return nil
    }

    public func edited(_ edit: TelegramEdit) { feed.delivered(edit) }
    public func discard(_ edit: TelegramEdit) { feed.stop(edit.token) }

    private func statusCard(_ text: String, refresh: Action) -> TelegramPage {
        var page = TelegramPage(text + "\n\n" + tr("Status only. For more access, select this project in Telegram settings on your Mac."))
        page.rows = [[button(tr("Refresh"), refresh), button(tr("Main menu"), .home)]]
        return page
    }

    private func route(_ action: Action, _ c: Context) -> Output {
        switch action {
        case .watch(let watch):
            guard let page = liveCard(watch, c) else { return expired }
            return .show(page)
        case .unwatch(let token):
            feed.stop(token)
            return .show(notice(tr("Live updates stopped. The agent keeps working.")))
        case .help:
            return .show(notice(tr("/projects · switch project\n/all · all projects\n/live · progress\n/results · recent results\n/agents · sessions\n/tasks · tasks\n/new · new task\n/cancel · clear draft\n/status · menu")
                + "\n\n" + tr(c.voice ? "Say “show projects”, “show sessions”, “show tasks”, “show progress”, “show results” or “main menu”. Reply with a voice message to dictate up to 55 seconds. Check the draft before sending." : "Enable voice in Telegram settings on your Mac.")))
        case .switcher(let start, let search): return projects(c, start: start, search: search)
        case .select(let path):
            guard path == nil || c.paths.contains(where: { $0 == path }) else { return expired }
            let unsent = draft
            clear()
            focus = path
            if let unsent { return draftMenu(unsent, c) }
            return .show(home(c))
        case .results(let start): return results(c, start: start)
        case .home: clear(); return .show(home(c))
        case .agents(let start):
            let list = c.visibleSessions.filter { focus == nil || $0.projectPath == focus }.sorted { ($0.lastActivity ?? .distantPast) > ($1.lastActivity ?? .distantPast) }
            return listPage(tr("Sessions") + " · " + title(c), list, start, Action.agents, c, empty: "No sessions yet") { s in
                button(tr(s.displayPhase().title) + " · " + label(s), .session(s.identity))
            }
        case .tasks(let start):
            let list = c.visibleTasks.filter { focus == nil || $0.folder == focus }
            return listPage(tr("Tasks") + " · " + title(c), list, start, Action.tasks, c, empty: "No tasks yet") { t in
                button(taskCaption(t, c), .task(t.id))
            }
        case .projects(let start):
            guard c.manage, !c.agents.isEmpty else { return .show(notice(tr("Allow tasks here and authorize an agent in Tasks on the Mac first."))) }
            return listPage(tr("Choose a project"), c.folders, start, Action.projects, c, empty: "Select a project with task access on the Mac.") { path in
                return button(project(path, c), .choose(path))
            }
        case .choose(let path):
            guard c.manage, c.folders.contains(path), !c.agents.isEmpty else {
                return .show(notice(tr("Allow tasks here and authorize an agent in Tasks on the Mac first.")))
            }
            var page = notice(project(path, c) + " · " + tr("Choose an agent"))
            page.rows.insert(contentsOf: c.agents.map { [button($0.rawValue, .write(.new(path, $0)))] }, at: 0)
            return .show(page)
        case .append(let text, let dest):
            clear()
            expires = now().addingTimeInterval(300)
            prefix = text
            if let dest { target = (expires, dest) }
            return .show(notice(tr("Send the next part as a new message. It will be added to your draft.")))
        case .write(let dest):
            let value = draft
            clear()
            if let value { return preview(value, dest, c) }
            target = (now().addingTimeInterval(300), dest)
            var page = notice(tr(c.voice ? "Send text or a voice message now. Review the draft before sending." : "Send text now. Review the draft before sending."))
            page.reply = dest
            return .show(page)
        case .session(let id), .read(let id):
            if case .session = action, let s = c.statusSessions.first(where: { $0.identity == id }) {
                return .show(statusCard(status(s), refresh: .session(id)))
            }
            guard let s = c.sessions.first(where: { $0.identity == id }), let folder = s.projectPath else { return expired }
            let readable = c.details && [.codex, .claude].contains(s.agent)
            if case .read = action { return readable ? .result(s) : expired }
            let time = s.lastActivity.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? ""
            let card = alert(session: s, canReply: c.replies)
            var page = TelegramPage(card.text + "\n" + time + " · " + (s.model ?? s.agent.title))
            page.reply = card.reply
            if page.reply != nil { page.rows.append([button(tr("Reply in Codex"), .write(.thread(id, folder)))]) }
            if readable { page.rows.append([button(tr("Last assistant text"), .read(id))]) }
            if s.displayPhase() == .running || s.displayPhase() == .attention {
                page.rows.append([button(tr("Live progress"), .watch(.session(id)))])
            }
            page.rows.append([button(tr("Refresh"), .session(id)), button(tr("Main menu"), .home)])
            return .show(page)
        case .report(let id):
            guard c.details, let t = c.tasks.first(where: { $0.id == id }), c.folders.contains(t.folder) else { return expired }
            let sections = [("Agent summary", t.summary), ("Review", t.review ?? ""), ("Task", t.goal)]
            let content = ([label(t), checks(t)] + sections.compactMap { heading, body in
                body.isEmpty ? nil : tr(heading) + "\n" + body
            }).joined(separator: "\n\n")
            let reply: Target? = c.manage && c.agents.contains(t.agent) && !t.isActive && !t.isOver ? .feedback(id) : nil
            var page = result(content, reply, .task(id, t.folder, diff: false))
            page.rows.insert([button(tr("Open task"), .task(id))], at: page.rows.count - 1)
            return .show(page)
        case .task(let id):
            if let t = c.statusTasks.first(where: { $0.id == id }) {
                return .show(statusCard(status(t), refresh: .task(id)))
            }
            guard let t = c.tasks.first(where: { $0.id == id }) else { return expired }
            let resume = c.manage && c.agents.contains(t.agent) && !t.isActive && !t.isOver
            let info = [status(t), c.details ? t.savedBranch : nil, stage(t), c.details ? shortened(t.title, to: 120) : nil]
            var page = TelegramPage(info.compactMap { $0 }.joined(separator: "\n"))
            if resume { page.reply = .feedback(id) }
            if c.details {
                page.rows.append([button(tr("Result and review"), .report(id))])
            }
            if c.details && c.patches && t.state == .ready && t.fingerprint != nil {
                page.rows.append([button(tr("Preview diff"), .patch(t))])
            }
            if t.isActive && c.manage { page.rows.append([button(tr("Stop task"), .review(.stop(t)))]) }
            if t.isActive { page.rows.append([button(tr("Live progress"), .watch(.task(id)))]) }
            if resume { page.rows.append([button(tr("Give feedback"), .write(.feedback(id))), button(tr("Retry"), .review(.resume(t, "")))]) }
            if c.branch && t.state == .ready && t.fingerprint != nil { page.rows.append([button(tr("Save as branch"), .review(.save(t)))]) }
            page.rows.append([button(tr("Refresh"), .task(id)), button(tr("Main menu"), .home)])
            return .show(page)
        case .patch(let t):
            guard c.details, c.patches, c.tasks.contains(t), t.state == .ready else { return expired }
            return .patch(t)
        case .review(let change):
            switch change {
            case .stop(let t): return confirm(label(t) + "\n" + tr("Stop task") + "?", change)
            case .resume(let t, _): return confirm(label(t) + "\n" + tr("Retry") + "?", change)
            case .save(let t): return confirm(label(t) + "\n" + checks(t) + "\n" + tr("Save a local branch and finish this task? The private copy will be removed."), change)
            default: return expired
            }
        case .confirm(let change):
            clear()
            switch change {
            case .start(let plan):
                guard c.manage, c.agents.contains(plan.agent), c.folders.contains(plan.folder) else { return expired }
                return .start(plan)
            case .send(let id, let path, let text):
                guard c.replies, let s = c.sessions.first(where: { $0.agent == .codex && $0.identity == id && $0.projectPath == path }) else { return expired }
                return .queue(s, text)
            case .stop(let t):
                guard c.manage, c.tasks.contains(where: { $0.id == t.id && $0.isActive && $0.started == t.started }) else { return expired }
                return .stop(t.id)
            case .resume(let t, let text):
                guard c.manage, c.agents.contains(t.agent), c.tasks.contains(t), !t.isOver, !t.isActive else { return expired }
                return .resume(t.id, text)
            case .save(let t):
                guard c.branch, c.tasks.contains(t), t.state == .ready, t.fingerprint != nil else { return expired }
                return .save(t.id)
            }
        case .more(let text, let destination, let access):
            guard access.allowed(c) else { return expired }
            return .show(result(text, destination, access))
        }
    }

    public func patch(_ t: AgentTask, changes: ReviewSnapshot) -> TelegramPage {
        let bytes = changes.patch.utf8
        let text = String(decoding: bytes.prefix(32000), as: UTF8.self)
        let note = bytes.count > 32000 ? tr("Partial diff. Open Tasks on the Mac for the full change.") + "\n" : ""
        return result(label(t) + "\n" + note + text, nil, .task(t.id, t.folder, diff: true))
    }

    public func result(_ text: String, session: CodexSession, canReply: Bool) -> TelegramPage {
        let reply: Target? = canReply && session.agent == .codex ? session.projectPath.map { .thread(session.identity, $0) } : nil
        return result(label(session) + "\n\n" + text, reply, .thread(session.identity, session.projectPath ?? ""))
    }

    private func result(_ text: String, _ destination: Target?, _ access: Content) -> TelegramPage {
        var part = ""
        var units = 0
        for character in text {
            units += character.utf16.count
            if units > 3600 { break }
            part.append(character)
        }
        guard !part.isEmpty else { return notice(tr("No recent assistant text found.")) }
        var page = notice(part)
        page.reply = destination
        if let destination { page.rows.insert([button(tr("Reply"), .write(destination))], at: 0) }
        if part.count < text.count {
            page.rows.insert([button(tr("Read more"), .more(String(text.dropFirst(part.count)), destination, access))], at: 0)
        }
        return page
    }
    private func listPage<T>(_ title: String, _ items: [T], _ offset: Int, _ next: (Int) -> Action,
                             _ c: Context, empty: String, _ make: (T) -> TelegramPage.Button) -> Output {
        let start = offset < items.count ? offset : 0
        let hint = c.paths.isEmpty ? "Select projects in Telegram settings on your Mac." : empty
        var page = notice(title + " · \(items.count)" + (items.isEmpty ? "\n" + tr(hint) : ""))
        if !c.paths.isEmpty {
            page.rows[0].insert(button(tr("Projects"), .switcher(0, "")), at: 0)
            if items.isEmpty, case .tasks = next(0), !c.agents.isEmpty, let action = newTask(c) {
                page.rows.insert([button(tr("＋ New task"), action)], at: 0)
            }
        }
        page.rows.insert(contentsOf: items.dropFirst(start).prefix(7).map { [make($0)] }, at: 0)
        if start > 0 { page.rows.insert([button(tr("Previous"), next(max(0, start - 7)))], at: page.rows.count - 1) }
        if start + 7 < items.count { page.rows.insert([button(tr("Next"), next(start + 7))], at: page.rows.count - 1) }
        return .show(page)
    }
}
