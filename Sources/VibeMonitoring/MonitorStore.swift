import AppKit
import Combine
import SwiftUI
import UserNotifications
import VibeMonitoringCore

@MainActor
final class MonitorStore: ObservableObject {
    let telegram = TelegramStore()
    @Published var snapshot = ScanSnapshot()
    private var isRefreshing = false
    private var relistRequested = false
    private let monitoringSince = Date()
    @Published var showFinished = true
    @Published var codexHome: String
    @Published var notifyOnFinish: Bool
    @Published var notifyOnAttention: Bool
    @Published var notificationIssue: String?
    @Published var focusedSession: SessionFocus?
    @Published var tab = DashboardTab.work {
        didSet { if !isDemo { UserDefaults.standard.set(tab.rawValue, forKey: "lastDashboardTab") } }
    }
    var remembersProject: Bool { !isDemo && UserDefaults.standard.object(forKey: "restoreProject") as? Bool != false }
    /// Task names paraphrase the conversation: shown on screen only, never in notifications or on disk.
    @Published var showTaskNames: Bool {
        didSet { if !isDemo { UserDefaults.standard.set(!showTaskNames, forKey: "hideTaskNames") } }
    }
    @Published private(set) var seen: SeenTurns {
        didSet {
            guard !isDemo, seen != oldValue, let data = try? JSONEncoder().encode(seen) else { return }
            UserDefaults.standard.set(data, forKey: "seenTurns")
        }
    }
    private let threadNames = CodexThreadNames()
    private var sleepObservers = Set<AnyCancellable>()
    @Published var agentFilter: AgentKind?
    @Published var claudeLimits: AgentLimitReport?
    @Published var claudeBridgeInstalled = false
    @Published var limitsIssue: String?
    @Published var teamClaudeEnabled: Bool
    @Published var notifyOnLowPool: Bool
    @Published var teamReport: TeamClaudeReport?
    @Published var teamIssue: String?
    @Published var teamRefreshing = false
    private var teamTask: Task<Void, Never>?
    @Published var teamActivity: TeamClaudeActivity?
    private var teamPolling = TeamClaudePolling()
    var openDashboards: Set<UUID> = []
    private var lastTeamMapping: Date?
    private var teamMapping: TeamClaudeClient.Mapping?
    private var teamIDs: Set<String>? { teamMapping?.team }
    var teamMappingUnavailable: Bool { monitoringTeam && lastTeamMapping != nil && teamIDs == nil }
    private var lowPoolAlerted = false
    var bridgeScriptChecked = false
    @Published private(set) var enabledAgents: Set<AgentKind>
    let isDemo: Bool
    let quickping: QuickpingStore
    let vpn: VPNStore
    let workspace: WorkspaceStore
    let worktrees: WorktreeStore
    let github = GitHubStore()
    let diagnostics = AgentDiagnosticStore()
    let load: ProcessLoadStore
    let layout: DashboardLayoutStore
    let control: AgentControlStore
    private let scanner = CodexScanner(listingInterval: JournalPolling.listingInterval)
    private let claudeScanner = ClaudeScanner(format: ClaudeJournalFormat(), listingInterval: JournalPolling.listingInterval)
    private let cursorScanner = CursorScanner(format: CursorJournalFormat(), listingInterval: JournalPolling.listingInterval)
    private let geminiScanner = GeminiScanner(format: GeminiJournalFormat())
    private let qwenScanner = QwenScanner(format: QwenJournalFormat())
    private let openCodeScanner = OpenCodeScanner()
    private let clineTasks = ClineTaskScanner(format: ClineTaskFormat())
    private let clineSessions = ClineSessionScanner()
    private var polling: Task<Void, Never>?
    private var loadObservation: AnyCancellable?

    init(demo: Bool = false, startPolling: Bool = true) {
        isDemo = demo
        showTaskNames = demo || !UserDefaults.standard.bool(forKey: "hideTaskNames")
        let saved = demo ? nil : UserDefaults.standard.data(forKey: "seenTurns").flatMap { try? JSONDecoder().decode(SeenTurns.self, from: $0) }
        seen = saved ?? SeenTurns(since: demo ? .distantPast : Date())
        quickping = QuickpingStore(demo: demo)
        vpn = VPNStore(demo: demo)
        workspace = WorkspaceStore(demo: demo)
        worktrees = WorktreeStore(demo: demo)
        load = ProcessLoadStore(demo: demo)
        layout = DashboardLayoutStore(demo: demo)
        control = AgentControlStore(demo: demo)
        codexHome = UserDefaults.standard.string(forKey: "codexHome") ?? CodexScanner.defaultHome().path
        teamClaudeEnabled = !demo && UserDefaults.standard.bool(forKey: "teamClaudeEnabled")
        notifyOnLowPool = !demo && UserDefaults.standard.bool(forKey: "notifyOnLowPool")
        notifyOnFinish = UserDefaults.standard.bool(forKey: "notifyOnFinish")
        notifyOnAttention = UserDefaults.standard.bool(forKey: "notifyOnAttention")
        let disabled = Set((UserDefaults.standard.stringArray(forKey: "disabledAgents") ?? []).compactMap(AgentKind.init(rawValue:)))
        enabledAgents = Set(AgentKind.allCases).subtracting(disabled)
        if demo {
            snapshot = DemoData.snapshot()
            let sample = DemoData.tasks()
            control.tasks.show(demo: sample.tasks, patches: [sample.tasks[0].id: sample.patch])
        }
        else {
            let prefs = UserDefaults.standard
            let destination = LaunchDestination(rawValue: prefs.string(forKey: "launchDestination") ?? "") ?? .last
            tab = destination.target(previous: prefs.string(forKey: "lastDashboardTab"), visible: layout.layout.tabs)
            if remembersProject { period = UsagePeriod(rawValue: prefs.integer(forKey: "lastUsagePeriod")) ?? .today }
        }
        worktrees.manualFolders = workspace.home.folders
        workspace.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &sleepObservers)
        workspace.$home.map(\.folders).removeDuplicates().dropFirst().sink { [weak self] folders in
            guard let self else { return }
            self.worktrees.manualFolders = folders
            Task { await self.worktrees.refreshIfDue(sessions: self.snapshot.sessions, force: true) }
        }.store(in: &sleepObservers)
        // Only the counts matter outside the task window.
        control.tasks.$tasks.map { [$0.filter(\.needsUser).count, $0.filter(\.isActive).count] }.removeDuplicates().dropFirst()
            .sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &sleepObservers)
        control.tasks.mayRun = { [weak vpn] in vpn?.mayPollServices == true }
        control.tasks.codexHome = { [weak self] in NSString(string: self?.codexHome ?? "").expandingTildeInPath }
        control.tasks.onFinish = { [weak self] task in self?.taskFinished(task) }
        loadObservation = load.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        quickping.canPoll = { [weak vpn] in vpn?.mayPollServices == true }
        github.canPoll = quickping.canPoll
        vpn.accessChanged = { [weak self] in
            self?.telegram.accessChanged()
            self?.github.objectWillChange.send()
            self?.quickping.objectWillChange.send()
            self?.objectWillChange.send()
        }
        if startPolling {
            load.sessions = { [weak self] in self?.snapshot.sessions ?? [] }
            load.monitoredAgents = { [weak self] in self?.enabledAgents ?? [] }
            load.ignore = { [weak self] session in
                guard let self, self.enabledAgents.contains(session.agent), !self.control.isWaiting(session) else { return true }
                let layout = self.layout.layout
                return !layout.pinned.contains(session.sessionKey) &&
                    (layout.muted.contains(session.sessionKey) || session.projectKey.map(layout.muted.contains) == true)
            }
            load.start()
            if !demo {
                control.onRequest = { [weak self] request in self?.permissionRequested(request) }
                telegram.attach(self)
                control.start()
                observeSleep()
                NotificationRouter.selectSession = { [weak self] identity in
                    if identity != nil { self?.tab = .work }
                    self?.focusedSession = identity.map { SessionFocus(identity: $0) }
                }
                NotificationRouter.selectTask = { [weak self] id in
                    self?.workspace.developmentPage = .tasks
                    self?.control.tasks.selected = id
                }
                if Bundle.main.bundleIdentifier != nil { UNUserNotificationCenter.current().delegate = NotificationRouter.shared }
            }
            polling = Task { [weak self] in
                while !Task.isCancelled {
                    await self?.refresh()
                    try? await Task.sleep(for: .seconds(JournalPolling.interval))
                }
            }
        }
    }

    deinit { polling?.cancel(); teamTask?.cancel() }

    private func observeSleep() {
        // Journals may have moved on while this Mac slept.
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in Task { await self?.refresh(relist: true) } }.store(in: &sleepObservers)
        // The first launch fixes the date before which finished turns are history.
        if UserDefaults.standard.data(forKey: "seenTurns") == nil, let data = try? JSONEncoder().encode(seen) {
            UserDefaults.standard.set(data, forKey: "seenTurns")
        }
    }

    func markSeen(_ sessions: [CodexSession]) { seen.mark(sessions) }

    func open(_ session: CodexSession) {
        markSeen([session])
        control.open(session, load: load.report, codexHome: codexHome)
    }

    func taskName(of session: CodexSession) -> String? { showTaskNames ? session.title : nil }

    /// The chosen tab may be gone: its last block was hidden, or the problem that showed it ended.
    var activeTab: DashboardTab { visibleTabs.contains(tab) ? tab : .work }

    var visibleTabs: [DashboardTab] {
        let tabs = layout.layout.tabs
        return DashboardTab.allCases.filter { tabs.contains($0) || ($0 == .network && vpn.needsAttention) }
    }

    @Published var period: UsagePeriod = .today {
        didSet { if remembersProject { UserDefaults.standard.set(period.rawValue, forKey: "lastUsagePeriod") } }
    }
    @Published private(set) var history: UsageHistory?
    @Published private(set) var historyProgress: String?
    @Published private(set) var historyError: String?
    private var historyTask: Task<Void, Never>?
    private var historyScanner = UsageHistoryScanner()

    private func resetHistory() {
        historyTask?.cancel()
        historyTask = nil
        historyScanner = UsageHistoryScanner()
        history = nil
        historyError = nil
        historyProgress = nil
    }

    func cancelHistory() {
        historyTask?.cancel()
        historyTask = nil
        historyProgress = nil
        historyError = "Read cancelled."
    }

    func refreshHistory(force: Bool = false) {
        guard !isDemo, historyTask == nil else { return }
        if !force {
            if historyError != nil { return }
            if let history, history.calendar.timeZone == Calendar.current.timeZone,
               Calendar.current.isDateInToday(history.checked), Date().timeIntervalSince(history.checked) < 30 { return }
        }
        let codex = enabledAgents.contains(.codex) ? URL(fileURLWithPath: NSString(string: codexHome).expandingTildeInPath) : nil
        let claude = enabledAgents.contains(.claude) ? ClaudeJournalFormat.defaultHome() : nil
        historyError = nil
        historyProgress = "Reading local journals…"
        let projects = worktrees.enabled && worktrees.hasScanned ? worktrees.snapshot : nil
        historyTask = Task(priority: .utility) { [weak self, historyScanner, monitoringTeam, teamMapping] in
            do {
                let report = try await historyScanner.scan(codexHome: codex, claudeHome: claude, teamEnabled: monitoringTeam, mapping: teamMapping, worktrees: projects) { [weak self] i, count in
                    guard i % max(1, count / 50) == 0 else { return }
                    Task { @MainActor [weak self] in
                        guard let self, self.historyScanner === historyScanner, self.historyTask != nil else { return }
                        self.historyProgress = "Reading journal \(i + 1)/\(count)…"
                    }
                }
                guard !Task.isCancelled else { return }
                // Both provider and project metadata may arrive during the initial read.
                // Reuse the event index before publishing totals.
                if let self, self.teamMapping != teamMapping ||
                    (projects == nil && self.worktrees.enabled && self.worktrees.hasScanned) {
                    self.historyTask = nil
                    self.refreshHistory(force: true)
                    return
                }
                self?.history = report
            } catch {
                guard !Task.isCancelled else { return }
                self?.historyError = "Could not read local usage."
            }
            self?.historyProgress = nil
            self?.historyTask = nil
        }
    }

    @Published private(set) var loadingModels: String?
    @Published private(set) var modelReadErrors = Set<String>()
    @Published private(set) var readProgress = ""
    private var modelReadTask: Task<Void, Never>?

    func cancelModelRead() { modelReadTask?.cancel() }

    func loadEarlierModels(_ ids: [String]) {
        guard modelReadTask == nil, !ids.isEmpty, !isDemo else { return }
        modelReadErrors.removeAll()
        modelReadTask = Task(priority: .utility) {
            defer { loadingModels = nil; modelReadTask = nil; readProgress = "" }
            for (index, id) in ids.enumerated() {
                guard !Task.isCancelled, enabledAgents.contains(.codex) else { break }
                loadingModels = id
                readProgress = "Reading journal \(index + 1)/\(ids.count)…"
                do { try await scanner.loadEarlierModels(id: id) }
                catch is CancellationError { break }
                catch { modelReadErrors.insert(id) }
            }
            if !Task.isCancelled { await refresh() }
        }
    }

    var activeCount: Int { snapshot.activeCount(load: load.report) }

    func displayPhase(for session: CodexSession) -> SessionPhase {
        load.report?.displayPhase(for: session) ?? session.displayPhase()
    }

    var sections: SessionSections {
        SessionSections(sessions: snapshot.sessions, layout: layout.layout, agent: agentFilter, showFinished: showFinished, seen: seen, expanded: layout.openSessions,
                        // With the hook, requests are known exactly and there is nothing to guess.
                        mayNeedPermission: { !control.claudeConnected && $0.mayNeedPermission(load: load.report?.sessions[$0.identity]) },
                        reason: { control.reason(for: $0) ?? $0.attention },
                        phase: { control.isWaiting($0) ? .attention : displayPhase(for: $0) })
    }

    /// `relist` also looks for new journals now instead of on the next periodic directory walk.
    func refresh(relist: Bool = false) async {
        if relist { relistRequested = true }
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        // A click during a background poll must still trigger a fresh directory walk.
        repeat {
            let force = relistRequested
            relistRequested = false
            await scan(relist: force)
        } while relistRequested
    }

    private func scan(relist: Bool) async {
        if isDemo { snapshot = DemoData.snapshot(); refreshClaudeLimits(); return }
        if monitoringTeam {
            if relist || Date().timeIntervalSince(lastTeamMapping ?? .distantPast) >= JournalPolling.listingInterval {
                lastTeamMapping = Date()
                let mapping = await Task.detached(priority: .utility) { try? TeamClaudeClient.detect()?.sessionMapping() }.value
                if monitoringTeam && mapping != teamMapping {
                    teamMapping = mapping
                    // Raw journal counters are independent of provider labels.
                    // Invalidate only the presentation. Keep a running read or cancellation.
                    history = nil
                }
            }
        }
        let home = URL(fileURLWithPath: NSString(string: codexHome).expandingTildeInPath)
        let previous = Dictionary(snapshot.sessions.map { ($0.identity, $0) }, uniquingKeysWith: { _, last in last })
        var parts: [ScanSnapshot] = []
        if enabledAgents.contains(.codex) { parts.append(await scanner.scan(home: home, relist: relist)) }
        if enabledAgents.contains(.claude) { parts.append(await claudeScanner.scan(home: ClaudeJournalFormat.defaultHome(), relist: relist)) }
        if enabledAgents.contains(.cursor) { parts.append(await cursorScanner.scan(home: CursorJournalFormat.defaultHome(), relist: relist)) }
        if enabledAgents.contains(.gemini) { parts.append(await geminiScanner.scan(home: GeminiJournalFormat.defaultHome())) }
        if enabledAgents.contains(.qwen) { parts.append(await qwenScanner.scan(home: QwenJournalFormat.defaultHome())) }
        if enabledAgents.contains(.opencode) { parts.append(await openCodeScanner.scan(home: OpenCodeScanner.defaultHome())) }
        if enabledAgents.contains(.cline) {
            let home = FileManager.default.homeDirectoryForCurrentUser
            parts.append(await clineTasks.scan(home: home))
            parts.append(await clineSessions.scan(home: home))
        }
        // A missing directory only matters for a Codex home the user chose explicitly.
        let customHome = UserDefaults.standard.string(forKey: "codexHome") != nil
        var next = ScanSnapshot.merged(parts, reportMissing: customHome ? [.codex] : [])
        if enabledAgents.contains(.codex) {
            let names = await threadNames.read(home: home)
            for i in next.sessions.indices where next.sessions[i].agent == .codex { next.sessions[i].title = names[next.sessions[i].id] }
        }
        if monitoringTeam {
            for i in next.sessions.indices where next.sessions[i].agent == .claude {
                let id = next.sessions[i].id
                next.sessions[i].claudeRoute = teamIDs.map { $0.contains(id) ? .team : .standard } ?? .unavailable
            }
        }
        snapshot = next
        refreshTeam(force: relist)
        if enabledAgents.contains(.claude) { refreshClaudeLimits() }
        Task { [weak self, worktrees] in
            let firstScan = !worktrees.hasScanned
            await worktrees.refreshIfDue(sessions: next.sessions)
            if firstScan, worktrees.enabled, worktrees.hasScanned, let self,
               self.history != nil, self.historyError == nil {
                self.refreshHistory(force: true)
            }
        }
        for session in next.sessions {
            let before = previous[session.identity]
            if telegram.settings.enabled {
                let ended = [.completed, .interrupted].contains(session.phase) && before?.phase == .running
                    && Date().timeIntervalSince(session.stateChangedAt ?? .distantPast) < 60
                if ended || session.needsAttentionNotification(previous: before, monitoringSince: monitoringSince) {
                    telegram.notify(session)
                }
            }
            if notifyOnFinish, session.phase == .completed, before?.phase == .running,
               let changed = session.stateChangedAt, Date().timeIntervalSince(changed) < 60 {
                await notify("\(session.agent.title) turn finished", session.projectName, id: "\(session.identity)-\(session.activeTurnID ?? "turn")", session: session.identity)
            } else if notifyOnAttention, session.needsAttentionNotification(previous: before, monitoringSince: monitoringSince) {
                await notify("\(session.agent.title) needs you", [session.projectName, session.attention?.title].compactMap { $0 }.joined(separator: " · "), id: Self.attentionID(session.identity), session: session.identity)
            }
        }
    }

    /// One notification per waiting session: the hook and the journal can report the same question.
    private static func attentionID(_ identity: String) -> String { "attention-\(identity)" }

    func telegramResult(_ session: CodexSession) async -> String? {
        switch session.agent {
        case .codex: return await scanner.latestAssistantText(for: session)
        case .claude: return await claudeScanner.latestAssistantText(for: session)
        default: return nil
        }
    }

    private func permissionRequested(_ request: ClaudePermissionRequest) {
        if var session = snapshot.sessions.first(where: { $0.identity == request.identity }) {
            session.phase = .attention
            session.attention = request.reason
            telegram.notify(session)
        }
        guard notifyOnAttention else { return }
        Task {
            await notify(request.isDecidable ? "Claude Code asks for permission" : "Claude Code needs you",
                         "\(request.projectName) · \(request.tool)", id: Self.attentionID(request.identity), session: request.identity)
        }
    }

    /// The project is named; the task text stays out of Notification Center.
    private func taskFinished(_ task: AgentTask) {
        telegram.notify(task)
        guard notifyOnFinish || notifyOnAttention else { return }
        let ui = AppLanguage.current
        Task { await notify(ui.string(task.state == .ready ? "A task is ready for you" : "A task ended without a result"), task.project, id: "task-\(task.id)", task: task.id) }
    }

    private func notify(_ title: String, _ body: String, id: String, session: String? = nil, task: UUID? = nil) async {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        if let session { content.userInfo[NotificationRouter.sessionKey] = session }
        if let task { content.userInfo[NotificationRouter.taskKey] = task.uuidString }
        content.title = title
        content.body = body
        content.sound = .default
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    var monitoringTeam: Bool { teamClaudeEnabled && enabledAgents.contains(.claude) }

    func setTeamClaude(_ enabled: Bool) {
        guard !isDemo else { return }
        teamClaudeEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "teamClaudeEnabled")
        resetTeam()
        Task { await refresh(relist: true) }
    }

    private func resetTeam() {
        teamTask?.cancel()
        teamTask = nil
        teamRefreshing = false
        teamPolling = TeamClaudePolling()
        teamActivity = nil
        lastTeamMapping = nil
        teamMapping = nil
        resetHistory()
        teamReport = nil
        teamIssue = nil
        lowPoolAlerted = false
    }

    func refreshTeam(force: Bool = false, manual: Bool = false) {
        guard monitoringTeam, !isDemo, !teamRefreshing, vpn.mayPollServices else { return }
        let live = teamActivity != nil && !openDashboards.isEmpty && snapshot.sessions.contains {
            $0.claudeRoute == .team && displayPhase(for: $0) == .running && !control.isWaiting($0)
        }
        guard let check = teamPolling.begin(live: live, force: force, manual: manual) else { return }
        teamRefreshing = true
        teamTask = Task { [weak self] in
            let client = TeamClaudeClient.detect()
            let reading = await client?.readPool(check)
            guard let self, !Task.isCancelled, self.monitoringTeam else { return }
            self.teamRefreshing = false
            self.teamPolling.finish(success: reading != nil)
            self.teamActivity = reading?.activity
            guard let reading else {
                self.teamIssue = client == nil ? "No supported tcclaude installation found in T3 Code."
                    : "Couldn’t refresh the pool. Try ↻ now or wait 1–5 minutes for an automatic retry."
                return
            }
            self.teamIssue = nil
            guard let report = reading.report else { return }
            self.teamReport = report
            if !report.low { self.lowPoolAlerted = false }
            if report.low && self.notifyOnLowPool && !self.lowPoolAlerted {
                self.lowPoolAlerted = true
                await self.notify("TeamClaude pool is low", "\(report.unflagged) of \(report.accounts.count) accounts without restrictions reported.", id: "teamclaude-low")
            }
        }
    }

    func setAgent(_ agent: AgentKind, enabled: Bool) {
        if enabled { enabledAgents.insert(agent) } else { enabledAgents.remove(agent) }
        telegram.resetChoices()
        if agent == .claude { resetTeam() }
        if agent == .codex { resetHistory(); if !enabled { cancelModelRead() } }
        let disabled = AgentKind.allCases.filter { !enabledAgents.contains($0) }.map(\.rawValue)
        UserDefaults.standard.set(disabled, forKey: "disabledAgents")
        if agentFilter.map({ !enabledAgents.contains($0) }) == true { agentFilter = nil }
        Task { await refresh(relist: true) }
    }

    func applyHome(_ path: String) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        resetHistory()
        focusedSession = nil
        codexHome = NSString(string: trimmed).expandingTildeInPath
        telegram.resetChoices()
        UserDefaults.standard.set(codexHome, forKey: "codexHome")
        Task { await refresh(relist: true) }
    }

    func setNotifications(_ path: ReferenceWritableKeyPath<MonitorStore, Bool>, key: String, _ enabled: Bool) {
        notificationIssue = nil
        if !enabled {
            self[keyPath: path] = false
            UserDefaults.standard.set(false, forKey: key)
            return
        }
        guard Bundle.main.bundleIdentifier != nil else {
            notificationIssue = "Notifications are available in the bundled .app."
            return
        }
        Task {
            do {
                let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
                self[keyPath: path] = granted
                UserDefaults.standard.set(granted, forKey: key)
                if !granted { notificationIssue = "Notifications are disabled in macOS Settings." }
            } catch { notificationIssue = "Notification permission could not be requested." }
        }
    }
}
