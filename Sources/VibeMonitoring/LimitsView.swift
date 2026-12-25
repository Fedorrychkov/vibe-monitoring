import AppKit
import SwiftUI
import VibeMonitoringCore

extension MonitorStore {
    var codexLimits: AgentLimitReport? {
        isDemo ? DemoData.limits().first { $0.agent == .codex } : AgentLimits.codex(from: snapshot.sessions)
    }

    func connectClaudeLimits() {
        guard !isDemo else { return }
        let bridge = ClaudeStatusLineBridge()
        let alert = NSAlert()
        alert.messageText = "Show Claude Code usage limits?"
        var text = """
        VibeMonitoring will set a status line command in \(bridge.settingsURL.path). \
        Claude Code passes its 5-hour and weekly limit percentages to that command, which saves them to \
        ~/Library/Application Support/VibeMonitoring. No token is read and nothing is sent anywhere.

        A backup is written to \(bridge.backupURL.lastPathComponent). settings.json is rewritten with sorted keys.
        """
        if let existing = bridge.existingCommand() {
            text += "\n\nYour current status line keeps working; it is called after the bridge:\n\(existing)"
        }
        text += "\n\nLimits appear after the next Claude Code reply in a subscription (not API key) session."
        alert.informativeText = text
        alert.addButton(withTitle: "Connect")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do { try bridge.install(); limitsIssue = nil } catch { limitsIssue = error.localizedDescription }
        refreshClaudeLimits()
    }

    func disconnectClaudeLimits() {
        guard !isDemo else { return }
        do { try ClaudeStatusLineBridge().uninstall(); limitsIssue = nil } catch { limitsIssue = error.localizedDescription }
        refreshClaudeLimits()
    }

    func refreshClaudeLimits() {
        if isDemo { claudeLimits = DemoData.limits().first { $0.agent == .claude }; claudeBridgeInstalled = true; return }
        let bridge = ClaudeStatusLineBridge()
        claudeBridgeInstalled = bridge.isInstalled
        if claudeBridgeInstalled && !bridgeScriptChecked {
            bridge.updateScriptIfInstalled()
            bridgeScriptChecked = true
        }
        claudeLimits = bridge.latestReport()
    }
}

extension MonitorStore {
    /// A window close to its limit, a low shared pool or a failed read.
    var limitsProblem: Bool {
        let low = teamReport?.low == true && teamReport?.stale() == false && teamIssue == nil
        let near = [codexLimits, claudeLimits].compactMap { $0 }.flatMap(\.windows).contains { !$0.isExpired && $0.usedPercent >= 90 }
        return limitsIssue != nil || (monitoringTeam && (low || teamIssue != nil)) || near
    }
}

struct LimitsCard: View {
    @ObservedObject var store: MonitorStore

    var body: some View {
        // Only these agents have plan limits; the others report tokens per session.
        let agents = [AgentKind.codex, .claude, .cursor].filter { store.enabledAgents.contains($0) }
        if !agents.isEmpty {
            let peaks = agents.compactMap { agent in peak(agent).map { (agent, $0) } }
            let team = store.monitoringTeam
            let low = store.teamReport?.low == true && store.teamReport?.stale() == false && store.teamIssue == nil
            BlockCard(block: .limits, symbol: "chart.bar.fill", title: "Usage limits", layout: store.layout,
                      problem: store.limitsProblem) {
                if peaks.isEmpty && !team { Text("No report yet") }
                if team {
                    if let report = store.teamReport, store.teamIssue == nil, !report.stale() {
                        Text("TeamClaude \(report.unflagged) of \(report.accounts.count) not limited")
                            .foregroundStyle(low ? Color.orange : .secondary)
                    } else if store.teamReport != nil {
                        Text("TeamClaude · last known")
                    } else { Text(LocalizedStringKey(store.teamIssue == nil ? "TeamClaude …" : "TeamClaude unavailable")) }
                }
                ForEach(peaks, id: \.0) { agent, window in
                    Text("\(agent == .claude ? "Claude" : agent.title) \(window.usedPercent, specifier: "%.0f")%")
                        .foregroundStyle(window.usedPercent >= 70 ? QuotaView.tint(window) : .secondary)
                        .help("\(window.title), the fullest one")
                }
            } content: {
                if team { TeamClaudeSection(store: store) }
                let rows = agents.filter { $0 != .claude || !team || peak(.claude) != nil }
                ForEach(rows) { agent in
                    if team || agent != rows.first { Divider() }
                    row(agent)
                }
                if let issue = store.limitsIssue {
                    Label(issue, systemImage: "exclamationmark.triangle").font(.system(size: 10)).foregroundStyle(Color.attention)
                }
            }
        }
    }

    /// The window closest to its limit; a window that has already reset says nothing.
    private func peak(_ agent: AgentKind) -> UsageWindow? {
        report(agent)?.windows.filter { !$0.isExpired }.max { $0.usedPercent < $1.usedPercent }
    }

    @ViewBuilder private func row(_ agent: AgentKind) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Text(agent.title).font(.system(size: 11, weight: .semibold))
                if let plan = report(agent)?.plan { Text(plan.capitalized).foregroundStyle(.secondary) }
                Spacer()
                if let observed = report(agent)?.observedAt {
                    Text("reported").foregroundStyle(.tertiary)
                    Text(observed, format: .relative(presentation: .numeric)).foregroundStyle(.secondary)
                }
            }.font(.system(size: 10))
            if let report = report(agent) {
                ForEach(Array(report.windows.enumerated()), id: \.offset) { _, window in
                    QuotaView(window: window, agent: agent)
                }
            } else {
                missing(agent)
            }
        }
    }

    @ViewBuilder private func missing(_ agent: AgentKind) -> some View {
        switch agent {
        case .codex:
            note("No quota report in recent Codex journals yet.")
        case .claude:
            if store.claudeBridgeInstalled {
                note("Connected. Waiting for the next Claude Code reply; API-key sessions have no plan limits.")
            } else {
                HStack(alignment: .firstTextBaseline) {
                    note("Claude Code reports limits only to its status line.")
                    Spacer()
                    Button("Connect…") { store.connectClaudeLimits() }.controlSize(.small).disabled(store.isDemo)
                }
            }
        case .cursor:
            note("Local Cursor transcripts provide no model, token counts or billing data.")
        case .gemini, .qwen, .opencode, .cline:
            note("No plan limits are stored locally. Token totals are shown per session.")
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func report(_ agent: AgentKind) -> AgentLimitReport? {
        switch agent {
        case .codex: return store.codexLimits
        case .claude: return store.claudeLimits
        case .cursor, .gemini, .qwen, .opencode, .cline: return nil
        }
    }
}

extension UsageWindow {
    var isExpired: Bool { resetsAt.map { $0 <= Date() } ?? false }
}

struct QuotaView: View {
    let window: UsageWindow
    var agent: AgentKind = .codex

    private var tint: Color { Self.tint(window) }

    static func tint(_ window: UsageWindow) -> Color {
        if window.isExpired { return .secondary }
        if window.usedPercent >= 90 { return .red }
        if window.usedPercent >= 70 { return .orange }
        return .indigo
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Group {
                    if window.label == nil, let minutes = window.minutes, minutes != 10_080 {
                        if minutes % 60 == 0 { Text("\(minutes / 60)h window") }
                        else { Text("\(minutes)m window") }
                    } else { Text(LocalizedStringKey(window.title)) }
                }
                Spacer()
                Text("\(window.usedPercent, specifier: "%.0f")% used").monospacedDigit()
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(.secondary.opacity(0.10))
                    Capsule().fill(tint)
                        .frame(width: geometry.size.width * min(100, max(0, window.usedPercent)) / 100)
                }
            }.frame(height: 4)
            if window.isExpired {
                Text("Window has reset since this report. Waiting for a new \(agent.title) report.").foregroundStyle(.secondary)
            } else if let reset = window.resetsAt {
                HStack(spacing: 3) {
                    Text("Resets")
                    Text(reset, format: .relative(presentation: .named))
                    Text("· \(reset.formatted(date: .abbreviated, time: .shortened))")
                }.foregroundStyle(.secondary)
            }
        }.font(.system(size: 10))
    }
}

private struct TeamClaudeSection: View {
    @ObservedObject var store: MonitorStore
    @State var expanded = false
    @State private var coolingDown = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                Text("TeamClaude").fontWeight(.semibold)
                if let report = store.teamReport {
                    let stale = report.stale() || store.teamIssue != nil
                    Text("\(report.unflagged) of \(report.accounts.count) accounts not limited")
                        .foregroundStyle(stale ? .secondary : report.low ? Color.orange : .primary)
                        .help("Accounts without a restriction in the last report. Model-specific limits may differ.")
                    Spacer(minLength: 2)
                    if stale { Text("Last seen").foregroundStyle(Color.attention) }
                    Text(min(report.observedAt, Date()), format: .relative(presentation: .numeric)).foregroundStyle(.secondary)
                } else { Spacer() }
                Button {
                    store.refreshTeam(manual: true)
                    coolingDown = true
                    Task {
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                        coolingDown = false
                    }
                } label: {
                    if store.teamRefreshing {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }.buttonStyle(.borderless).disabled(store.teamRefreshing || coolingDown || store.isDemo || !store.vpn.mayPollServices)
                    .accessibilityLabel("Refresh TeamClaude").help("Refresh TeamClaude")
            }
            if store.teamMappingUnavailable && store.teamIssue == nil {
                Text("T3 session mapping unavailable. Terminal resume for Claude is paused.").foregroundStyle(Color.attention)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !store.isDemo && !store.vpn.mayPollServices {
                Text("Pool updates paused until network access is confirmed.").foregroundStyle(.secondary)
            } else if let issue = store.teamIssue {
                Text(issue).foregroundStyle(Color.attention).fixedSize(horizontal: false, vertical: true)
            } else if store.teamReport == nil { Text("Checking pool…").foregroundStyle(.secondary) }
            if let report = store.teamReport {
                HStack(spacing: 5) {
                    Text("You · 7d").foregroundStyle(.secondary)
                    Text("\(report.requests) requests · \(report.tokens) tokens")
                    Spacer(minLength: 2)
                    Text("\(report.share, specifier: "%.1f")% of pool").foregroundStyle(.secondary)
                }.monospacedDigit()
                let activity = report.stale() ? nil : store.teamActivity
                let recent = activity?.recent() ?? []
                if let activity {
                    HStack {
                        Text("Shared pool").fontWeight(.medium)
                        if let count = activity.rotation { Text("\(count) in rotation").foregroundStyle(.secondary) }
                        Spacer()
                        if let last = recent.first {
                            Text(verbatim: last.name).lineLimit(1).truncationMode(.middle)
                            Text(last.at, style: .relative).foregroundStyle(.secondary)
                        }
                    }.help("Latest activity across the team. No request IDs are available.")
                    if let last = recent.first {
                        Text("Latest model · \(last.model) · any team member")
                            .foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                DisclosureGroup("TeamClaude accounts", isExpanded: $expanded) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(report.accounts.enumerated()), id: \.offset) { index, account in
                            if index > 0 { Divider() }
                            HStack(spacing: 6) {
                                if account.current { Image(systemName: "arrowtriangle.right.fill").foregroundStyle(.tint) }
                                Text(verbatim: account.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 2)
                                if let status = account.status {
                                    Text(verbatim: status).foregroundStyle(Color.attention).lineLimit(1)
                                }
                            }
                            HStack(spacing: 12) {
                                meter("5h", account.hourly)
                                meter("7d", account.weekly)
                                if let fable = account.fable { Text("Fable \(fable)%").foregroundStyle(.secondary) }
                            }.monospacedDigit()
                            if let event = recent.first(where: { $0.name == account.name }) {
                                HStack(spacing: 5) {
                                    Image(systemName: "waveform").foregroundStyle(Date().timeIntervalSince(event.at) < 30 ? Color.teal : .secondary)
                                    Text(verbatim: event.model).lineLimit(1)
                                    Text(event.at, format: .relative(presentation: .numeric))
                                }.foregroundStyle(.secondary)
                            }
                        }
                        Text("Usage and approximate resets at last check. A dash means no reading.")
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }.padding(.top, 4)
                }
            }
        }.font(.system(size: 10)).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func meter(_ label: String, _ meter: TeamClaudeReport.Meter) -> some View {
        HStack(spacing: 4) {
            Text(label).foregroundStyle(.secondary)
            Text(meter.percent.map { "\($0)%" } ?? "–")
                .foregroundStyle((meter.percent ?? 0) >= 90 ? Color.orange : .primary)
            if let reset = meter.reset { Text(reset).foregroundStyle(.secondary) }
        }
    }
}

extension DemoPreview {
    static func configureTeam(_ monitor: MonitorStore) throws {
        monitor.teamClaudeEnabled = true
        monitor.teamReport = TeamClaudeReport(output: Data("""
        Demo → example.invalid
        ▶ Atlas  5h  32% ↻2h  7d  46% ↻4d  fable 10%
          Nova   5h    -      7d  63% ↻1d
          Orbit  5h  12% ↻3h  7d  98% ↻1d  7d spent

        over 7d you used 230 requests, 12.5M tokens — 4.2% of the pool
        """.utf8))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        monitor.teamActivity = try decoder.decode(TeamClaudeActivity.self, from: Data("""
        {"rotation":2,"events":[{"model":"claude-opus-5-6","name":"Atlas","at":\(Date().timeIntervalSince1970 - 4)}]}
        """.utf8))
        guard monitor.teamReport != nil else { throw CocoaError(.fileReadCorruptFile) }
    }

    static func writeTeam(to path: String) throws {
        let monitor = MonitorStore(demo: true, startPolling: false)
        try configureTeam(monitor)
        try render(TeamClaudeSection(store: monitor, expanded: true).padding(14).cardBackground().padding(20),
                   size: NSSize(width: 440, height: 394), to: path)
    }
}
