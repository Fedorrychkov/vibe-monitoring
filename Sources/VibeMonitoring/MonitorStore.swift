import AppKit
import Combine
import SwiftUI
import UserNotifications
import VibeMonitoringCore

@MainActor
final class MonitorStore: ObservableObject {
    @Published var snapshot = ScanSnapshot()
    private var isRefreshing = false
    @Published var showFinished = true
    @Published var codexHome: String
    @Published var notifyOnFinish: Bool
    @Published var notificationIssue: String?
    @Published var agentFilter: AgentKind?
    @Published var claudeLimits: AgentLimitReport?
    @Published var claudeBridgeInstalled = false
    @Published var limitsIssue: String?
    var bridgeScriptChecked = false
    @Published private(set) var enabledAgents: Set<AgentKind>
    let isDemo: Bool
    let quickping: QuickpingStore
    let vpn: VPNStore
    let worktrees: WorktreeStore
    let load: ProcessLoadStore
    let layout: DashboardLayoutStore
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
        quickping = QuickpingStore(demo: demo)
        vpn = VPNStore(demo: demo)
        worktrees = WorktreeStore(demo: demo)
        load = ProcessLoadStore(demo: demo)
        layout = DashboardLayoutStore(demo: demo)
        codexHome = UserDefaults.standard.string(forKey: "codexHome") ?? CodexScanner.defaultHome().path
        notifyOnFinish = UserDefaults.standard.bool(forKey: "notifyOnFinish")
        let disabled = Set((UserDefaults.standard.stringArray(forKey: "disabledAgents") ?? []).compactMap(AgentKind.init(rawValue:)))
        enabledAgents = Set(AgentKind.allCases).subtracting(disabled)
        if demo { snapshot = DemoData.snapshot() }
        loadObservation = load.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        if startPolling {
            load.sessions = { [weak self] in self?.snapshot.sessions ?? [] }
            load.start()
            polling = Task { [weak self] in
                while !Task.isCancelled {
                    await self?.refresh()
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                }
            }
        }
    }

    deinit { polling?.cancel() }

    var activeCount: Int { snapshot.activeCount(load: load.report) }

    func displayPhase(for session: CodexSession) -> SessionPhase {
        load.report?.displayPhase(for: session) ?? session.displayPhase()
    }

    var sections: SessionSections {
        SessionSections(sessions: snapshot.sessions, layout: layout.layout, agent: agentFilter, showFinished: showFinished,
                        phase: displayPhase(for:))
    }

    /// `relist` also looks for new journals now instead of on the next periodic directory walk.
    func refresh(relist: Bool = false) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        if isDemo { snapshot = DemoData.snapshot(); refreshClaudeLimits(); return }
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
        let next = ScanSnapshot.merged(parts, reportMissing: customHome ? [.codex] : [])
        snapshot = next
        if enabledAgents.contains(.claude) { refreshClaudeLimits() }
        Task { [worktrees] in await worktrees.refreshIfDue(sessions: next.sessions) }
        guard notifyOnFinish else { return }
        for session in next.sessions where session.phase == .completed {
            guard previous[session.identity]?.phase == .running,
                  let finished = session.stateChangedAt, Date().timeIntervalSince(finished) < 60 else { continue }
            let content = UNMutableNotificationContent()
            content.title = "\(session.agent.title) turn finished"
            content.body = session.projectName
            content.sound = .default
            let request = UNNotificationRequest(identifier: "\(session.identity)-\(session.activeTurnID ?? "turn")",
                                                content: content, trigger: nil)
            try? await UNUserNotificationCenter.current().add(request)
        }
    }

    func setAgent(_ agent: AgentKind, enabled: Bool) {
        if enabled { enabledAgents.insert(agent) } else { enabledAgents.remove(agent) }
        let disabled = AgentKind.allCases.filter { !enabledAgents.contains($0) }.map(\.rawValue)
        UserDefaults.standard.set(disabled, forKey: "disabledAgents")
        if agentFilter.map({ !enabledAgents.contains($0) }) == true { agentFilter = nil }
        Task { await refresh() }
    }

    func applyHome(_ path: String) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        codexHome = NSString(string: trimmed).expandingTildeInPath
        UserDefaults.standard.set(codexHome, forKey: "codexHome")
        Task { await refresh() }
    }

    func setNotifications(_ enabled: Bool) {
        notificationIssue = nil
        if !enabled {
            notifyOnFinish = false
            UserDefaults.standard.set(false, forKey: "notifyOnFinish")
            return
        }
        guard Bundle.main.bundleIdentifier != nil else {
            notificationIssue = "Notifications are available in the bundled .app."
            return
        }
        Task {
            do {
                let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
                notifyOnFinish = granted
                UserDefaults.standard.set(granted, forKey: "notifyOnFinish")
                if !granted { notificationIssue = "Notifications are disabled in macOS Settings." }
            } catch { notificationIssue = "Notification permission could not be requested." }
        }
    }
}
