import Foundation

public struct TelegramPage: Sendable {
    public struct Button: Sendable {
        public let title: String
        public let key: String
    }
    public let text: String
    public var rows: [[Button]] = []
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
    private enum Action {
        case home, agents(Int), tasks(Int), projects(Int), choose(String), session(String), task(UUID)
        case read(String), write(Target), review(Change), confirm(Change), more(String, Target?)
        case patch(AgentTask), append(String, Target?)
    }
    private var buttons: [String: (Date, Action)] = [:]
    private var replies: [Int64: (Date, Target)] = [:]
    private var target: (Date, Target)?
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
    public func alert(task: AgentTask, canReply: Bool) -> TelegramPage {
        prune()
        var page = TelegramPage(status(task))
        page.rows = [[button(tr("Open task"), .task(task.id))]]
        if canReply, !task.isOver && !task.isActive { page.reply = .feedback(task.id) }
        return page
    }
    private func project(_ path: String, _ c: Context) -> String {
        let name = (path as NSString).lastPathComponent
        let same = c.folders.filter { ($0 as NSString).lastPathComponent == name }
        guard same.count > 1, let index = same.firstIndex(of: path) else { return name }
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
        case .ready: return task.issue == nil ? "Ready for review" : "Stopped with changes"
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

    public func home(_ c: Context) -> TelegramPage {
        let sessions = c.visibleSessions
        let tasks = c.visibleTasks
        let count = sessions.filter { $0.displayPhase() == .running }.count
        let waiting = sessions.filter { $0.displayPhase() == .attention }.count
        let hint: String
        if c.showAllStatuses {
            hint = tr("All project statuses. Details and actions are limited to selected projects.")
        } else if c.folders.isEmpty {
            hint = tr("Select projects in Telegram settings on your Mac.")
        } else {
            hint = tr("Choose a session or task. Reply to its card to continue. /cancel clears a draft.")
        }
        var page = TelegramPage("VibeMonitoring\n" +
            ui.format("%lld active sessions · %lld need you", count, waiting) + "\n" +
            ui.format("%lld tasks running or queued · %lld to review", tasks.filter(\.isActive).count, tasks.filter(\.needsUser).count)
            + "\n\n" + hint
            + (c.voice ? "\n" + tr("Voice messages up to 55 seconds become editable drafts.") : ""))
        page.rows = [[button(tr("Sessions"), .agents(0)), button(tr("Tasks"), .tasks(0))]]
        if c.manage && !c.folders.isEmpty { page.rows.append([button(tr("＋ New task"), .projects(0))]) }
        page.rows.append([button(tr("Refresh"), .home)])
        return page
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
        if !dictated && value.hasPrefix("/") {
            clear()
            switch value {
            case "/start", "/help", "/status", "/menu", "/cancel": return .show(home(c))
            case "/agents", "/sessions": return route(.agents(0), c)
            case "/tasks": return route(.tasks(0), c)
            case "/new": return route(.projects(0), c)
            default: return .show(notice(tr("Use /status, /agents, /tasks, /new or /cancel.")))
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
        draft = value; expires = now().addingTimeInterval(300)
        var page = notice(tr("Draft · choose where to send it") + "\n\n" + value)
        page.rows = [[button(tr("Sessions"), .agents(0)), button(tr("Tasks"), .tasks(0))]]
        if c.manage && !c.folders.isEmpty { page.rows.append([button(tr("＋ New task"), .projects(0))]) }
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
    private func statusCard(_ text: String, refresh: Action) -> TelegramPage {
        var page = TelegramPage(text + "\n\n" + tr("Status only. For more access, select this project in Telegram settings on your Mac."))
        page.rows = [[button(tr("Refresh"), refresh), button(tr("Main menu"), .home)]]
        return page
    }

    private func route(_ action: Action, _ c: Context) -> Output {
        switch action {
        case .home: clear(); return .show(home(c))
        case .agents(let start):
            let list = c.visibleSessions.sorted { ($0.lastActivity ?? .distantPast) > ($1.lastActivity ?? .distantPast) }
            return listPage(tr("Sessions"), list, start, Action.agents) { s in
                button(tr(s.displayPhase().title) + " · " + label(s), .session(s.identity))
            }
        case .tasks(let start):
            return listPage(tr("Tasks"), c.visibleTasks, start, Action.tasks) { t in button(label(t), .task(t.id)) }
        case .projects(let start):
            guard c.manage, !c.agents.isEmpty else { return .show(notice(tr("Allow tasks here and authorize an agent in Tasks on the Mac first."))) }
            return listPage(tr("Choose a project"), c.folders, start, Action.projects) { path in
                return button(project(path, c), .choose(path))
            }
        case .choose(let path):
            guard c.manage, c.folders.contains(path) else { return expired }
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
            page.rows.append([button(tr("Refresh"), .session(id)), button(tr("Main menu"), .home)])
            return .show(page)
        case .task(let id):
            if let t = c.statusTasks.first(where: { $0.id == id }) {
                return .show(statusCard(status(t), refresh: .task(id)))
            }
            guard let t = c.tasks.first(where: { $0.id == id }) else { return expired }
            let resume = c.manage && c.agents.contains(t.agent) && !t.isActive && !t.isOver
            var page = alert(task: t, canReply: resume)
            let phase = ["coding": "Reading and editing the code", "reviewing": "Review", "testing": "Check"]
            let progress = t.steps.last.flatMap { phase[$0.phase] }.map(tr)
            let info = [c.details ? t.savedBranch : nil, t.isActive ? progress : nil, c.details ? t.title : nil]
            page = TelegramPage(([page.text] + info.compactMap { $0 }).joined(separator: "\n"))
            if resume { page.reply = .feedback(id) }
            if c.details {
                let content = [t.goal, t.summary, t.review].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")
                if !content.isEmpty { page.rows.append([button(tr("Result and review"), .more(content, page.reply))]) }
            }
            if c.details && c.patches && t.state == .ready && t.fingerprint != nil {
                page.rows.append([button(tr("Preview diff"), .patch(t))])
            }
            if t.isActive && c.manage { page.rows.append([button(tr("Stop task"), .review(.stop(t)))]) }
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
        case .more(let text, let destination):
            guard c.details else { return expired }
            return .show(result(text, destination))
        }
    }

    public func patch(_ t: AgentTask, changes: ReviewSnapshot) -> TelegramPage {
        let bytes = changes.patch.utf8
        let text = String(decoding: bytes.prefix(32000), as: UTF8.self)
        let note = bytes.count > 32000 ? tr("Partial diff. Open Tasks on the Mac for the full change.") + "\n" : ""
        return result(label(t) + "\n" + note + text, nil)
    }

    public func result(_ text: String, session: CodexSession, canReply: Bool) -> TelegramPage {
        let reply: Target? = canReply && session.agent == .codex ? session.projectPath.map { .thread(session.identity, $0) } : nil
        return result(label(session) + "\n\n" + text, reply)
    }

    private func result(_ text: String, _ destination: Target?) -> TelegramPage {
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
            page.rows.insert([button(tr("Read more"), .more(String(text.dropFirst(part.count)), destination))], at: 0)
        }
        return page
    }
    private func listPage<T>(_ title: String, _ items: [T], _ start: Int, _ next: (Int) -> Action,
                             _ make: (T) -> TelegramPage.Button) -> Output {
        var page = notice(title + " · \(items.count)" + (items.isEmpty ? "\n" + tr("Nothing here yet. Check project access on the Mac.") : ""))
        page.rows.insert(contentsOf: items.dropFirst(start).prefix(7).map { [make($0)] }, at: 0)
        if start + 7 < items.count { page.rows.insert([button(tr("Next"), next(start + 7))], at: page.rows.count - 1) }
        return .show(page)
    }
}
