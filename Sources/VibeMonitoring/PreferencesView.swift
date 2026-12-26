import SwiftUI
import UniformTypeIdentifiers
import VibeMonitoringCore

struct PreferencesView: View {
    @ObservedObject var store: MonitorStore
    @ObservedObject var control: AgentControlStore
    @ObservedObject var worktrees: WorktreeStore
    @ObservedObject var load: ProcessLoadStore
    @AppStorage(AppLanguage.key) private var language = AppLanguage.system
    @AppStorage(SettingsTab.key) private var tab = SettingsTab.panel
    @Environment(\.openWindow) private var openWindow
    @State private var path = ""
    @State private var choosingDirectory = false

    private var selectedTab: SettingsTab {
        (tab == .vpn && !store.layout.layout.vpnAvailable) || (tab == .telegram && store.isDemo) ? .panel : tab
    }

    var body: some View {
        VStack(spacing: 8) {
            Picker("Settings", selection: Binding(get: { selectedTab }, set: { tab = $0 })) {
                Text("Panel").tag(SettingsTab.panel)
                Text("Agents").tag(SettingsTab.agents)
                if store.layout.layout.vpnAvailable { Text("VPN").tag(SettingsTab.vpn) }
                Text("Services").tag(SettingsTab.services)
                if !store.isDemo { Text(verbatim: "Telegram").tag(SettingsTab.telegram) }
                Text("Privacy").tag(SettingsTab.privacy)
            }
            .labelsHidden().pickerStyle(.segmented).padding(.horizontal, 12)
            content.formStyle(.grouped)
        }
        .padding(12).frame(width: 570, height: 610)
        .onAppear { path = store.codexHome }
        .fileImporter(isPresented: $choosingDirectory, allowedContentTypes: [.folder]) { result in
            if case let .success(url) = result { path = url.path; store.applyHome(path) }
        }
    }

    @ViewBuilder private var content: some View {
        switch selectedTab {
        case .panel:
            Form {
                Section {
                    Picker("Language", selection: $language) {
                        Text("System default").tag(AppLanguage.system)
                        Text(verbatim: "English").tag(AppLanguage.english)
                        Text(verbatim: "Русский").tag(AppLanguage.russian)
                    }
                    .pickerStyle(.menu)
                }
                StartupSection(store: store)
                Section("Dashboard") {
                    DashboardShortcutPicker(demo: store.isDemo)
                    LabeledContent("Open the dashboard from any app.") {
                        Button("Show guide") {
                            store.tab = .work
                            store.layout.showGuide()
                            openWindow(id: "dashboard")
                        }
                    }.font(.caption)
                }
                Section("Blocks") {
                    LayoutEditor(store: store.layout).frame(height: store.layout.layout.vpnAvailable ? 296 : 264)
                }
                Section("Task names") {
                    Toggle("Show task names", isOn: $store.showTaskNames)
                    Text("Claude Code and Codex name their sessions, often after your first message. Names are read from local files, shown only on screen, and never put in notifications or saved.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Section("Notifications") {
                    Toggle("Notify when an observed active turn finishes", isOn: Binding(
                        get: { store.notifyOnFinish }, set: { store.setNotifications(\.notifyOnFinish, key: "notifyOnFinish", $0) }
                    ))
                    Toggle("Notify when an agent needs you", isOn: Binding(
                        get: { store.notifyOnAttention }, set: { store.setNotifications(\.notifyOnAttention, key: "notifyOnAttention", $0) }
                    ))
                    if let issue = store.notificationIssue { Text(issue).font(.caption).foregroundStyle(Color.attention) }
                }
            }
        case .agents:
            Form {
                Section("Agents") {
                    ForEach(AgentKind.allCases) { agent in
                        Toggle(isOn: Binding(
                            get: { store.enabledAgents.contains(agent) }, set: { store.setAgent(agent, enabled: $0) }
                        )) {
                            HStack(spacing: 6) {
                                Text("Monitor \(agent.title)")
                                if agent.isExperimental {
                                    Text("Experimental").font(.caption2).foregroundStyle(.secondary)
                                        .padding(.horizontal, 5).padding(.vertical, 1)
                                        .overlay(Capsule().strokeBorder(.secondary.opacity(0.4)))
                                }
                            }
                        }
                    }
                    Toggle("Show agent git worktrees", isOn: $worktrees.enabled)
                    Toggle("Show CPU and memory load", isOn: $load.enabled)
                    Text("Claude Code: ~/.claude/projects (or $CLAUDE_CONFIG_DIR). Grok Build (Cursor): ~/.cursor/projects/*/agent-transcripts. Cursor transcripts have no timestamps or token counts, so its status is inferred from file writes.")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("Experimental: Gemini CLI (~/.gemini/tmp), Qwen Code (~/.qwen/projects), OpenCode (~/.local/share/opencode, read-only), Cline and Roo Code (editor storage and ~/.cline/data). These readers follow each agent's public source and have not been confirmed on a real installation. Models used through them, such as DeepSeek, Llama or local Ollama models, are shown by name. Agents that are not installed are skipped silently.")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("Load: CPU and memory of your own processes, read locally every 3 seconds. Agent processes are matched to sessions by project folder and include the builds and tools they start. Agent diagnostics show PIDs and flag sustained activity after a turn or a long gap in journal updates. Command arguments are never displayed or kept. Processes stay under your control.")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("Worktrees: repositories are found from session folders and ~/.codex, ~/.claude, ~/.cursor and ~/.t3 worktree folders. Git is run read-only once a minute; Prune is the only action that changes git metadata.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Agent control · off by default") {
                    LabeledContent("Exact Claude Code permission requests") {
                        if control.claudeConnected { Button("Disconnect") { control.disconnectClaude() } }
                        else { Button("Connect…") { control.connectClaude() }.disabled(store.isDemo) }
                    }
                    Text("Claude Code does not record that it waits for permission, so without this the panel can only guess. Adds one hook to Claude Code settings. The panel then shows the whole command with Allow once and Deny. Without an answer in a minute, or while VibeMonitoring is closed, Claude Code asks as usual. Questions and plans are always answered in Claude Code.")
                        .font(.caption).foregroundStyle(.secondary)
                    LabeledContent("Tasks in copies of projects") {
                        if control.tasks.allowed.isEmpty { Text("Asked at the first start").foregroundStyle(.secondary) }
                        else { Button("Take back permission") { control.tasks.revoke(); control.objectWillChange.send() } }
                    }
                    Text("A task starts Codex, Claude Code or TeamClaude in a private copy of one project. Nothing reaches your folder until you take the result. Taking the permission back stops running tasks.")
                        .font(.caption).foregroundStyle(.secondary)
                    Toggle("Allow Dev Center chat until quit", isOn: $control.localChat).disabled(store.isDemo)
                    Toggle("Send messages to Codex sessions", isOn: $control.codexMessages)
                    Text("Shows a message field in the details of a Codex session and passes your text to `codex queue`. An idle session is asked to continue, which starts a new turn and uses your Codex limits.")
                        .font(.caption).foregroundStyle(.secondary)
                    if let issue = control.issue { Text(issue).font(.caption).foregroundStyle(Color.attention) }
                }
                Section("TeamClaude · T3 Code") {
                    Toggle("Show TeamClaude limits and resume matched sessions with tcclaude", isOn: Binding(
                        get: { store.teamClaudeEnabled }, set: { store.setTeamClaude($0) }
                    )).disabled(store.isDemo || !store.enabledAgents.contains(.claude))
                    Text("Checks limits every minute and pool activity every 10 seconds during a TeamClaude run with the panel open. Uses local T3 session IDs and the configured npm client for authentication. Account data stays in memory.")
                        .font(.caption).foregroundStyle(.secondary)
                    if store.monitoringTeam {
                        Toggle("Notify when two or fewer accounts have no reported restrictions", isOn: Binding(
                            get: { store.notifyOnLowPool }, set: { store.setNotifications(\.notifyOnLowPool, key: "notifyOnLowPool", $0) }
                        )).disabled(store.isDemo)
                        if let issue = store.notificationIssue ?? store.teamIssue { Text(issue).font(.caption).foregroundStyle(Color.attention) }
                    }
                }
                Section("Limits") {
                    LabeledContent("Claude Code status line bridge") {
                        if store.claudeBridgeInstalled {
                            Button("Disconnect") { store.disconnectClaudeLimits() }
                        } else {
                            Button("Connect…") { store.connectClaudeLimits() }
                        }
                    }.disabled(store.isDemo)
                    Text("Codex limits come from its journals. Claude Code passes 5-hour and weekly limits only to its status line, so the bridge saves that input locally and then runs your previous status line command. Disconnect restores it. Cursor usage is not available without its sign-in token, which VibeMonitoring does not read.")
                        .font(.caption).foregroundStyle(.secondary)
                    if let issue = store.limitsIssue { Text(issue).font(.caption).foregroundStyle(Color.attention) }
                }
                Section("Codex") {
                    TextField("Codex home", text: $path).onSubmit { store.applyHome(path) }
                        .textFieldStyle(.roundedBorder)
                    HStack {
                        Button("Choose folder…") { choosingDirectory = true }
                        Button("Apply") { store.applyHome(path) }
                        Button("Use default") { path = CodexScanner.defaultHome().path; store.applyHome(path) }
                    }
                    Text("Choose the directory containing sessions/, normally ~/.codex. Only recent journal tails are read; unchanged files are skipped.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        case .vpn:
            Form { VPNPreferencesView(store: store.vpn, activeTurns: store.activeCount) }
        case .services:
            Form { QuickpingPreferencesView(store: store.quickping) }
        case .telegram:
            if !store.isDemo {
                TelegramPreferences(bot: store.telegram, control: control,
                    folders: Set(store.taskFolders + store.snapshot.sessions.compactMap(\.projectPath) +
                        control.tasks.tasks.map(\.folder)).filter { $0.hasPrefix("/") && $0 != "/" }.sorted())
            }
        case .privacy:
            Form {
                Section("Privacy") {
                    Text("Session monitoring reads local files. Optional GitHub checks send repository and commit identifiers via gh. TeamClaude and Quickping contact their configured services when enabled. Running a network check contacts the selected destination.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if store.layout.layout.vpnAvailable {
                    Section("VPN") {
                        Text("Refreshing a subscription contacts its provider. An enabled VPN routes traffic through the selected server according to your rules.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section("Browser · optional") {
                    Text("Brave can keep a separate browser profile for your web tools and offers WebRTC privacy controls. Browser settings apply to browser traffic; system VPN protection also covers CLI tools and other apps.")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Link("Get Brave", destination: URL(string: "https://brave.com/download/")!)
                        Link("WebRTC privacy settings", destination: URL(string: "https://support.brave.app/hc/en-us/articles/360017989132-How-do-I-change-my-Privacy-Settings")!)
                    }
                    Text("For a browser proxy, review WebRTC's Disable Non-Proxied UDP option. With the built-in system VPN, DNS belongs to the tunnel configuration. Brave is optional and is not bundled with VibeMonitoring.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}
