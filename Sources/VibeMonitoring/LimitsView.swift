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

struct LimitsCard: View {
    @ObservedObject var store: MonitorStore

    var body: some View {
        // Only these agents have plan limits; the others report tokens per session.
        let agents = [AgentKind.codex, .claude, .cursor].filter { store.enabledAgents.contains($0) }
        if !agents.isEmpty {
            let peaks = agents.compactMap { agent in peak(agent).map { (agent, $0) } }
            BlockCard(block: .limits, symbol: "chart.bar.fill", title: "Usage limits", layout: store.layout,
                      problem: store.limitsIssue != nil || peaks.contains { $0.1.usedPercent >= 90 }) {
                if peaks.isEmpty { Text("No report yet") }
                ForEach(peaks, id: \.0) { agent, window in
                    Text("\(agent == .claude ? "Claude" : agent.title) \(window.usedPercent, specifier: "%.0f")%")
                        .foregroundStyle(window.usedPercent >= 70 ? QuotaView.tint(window) : .secondary)
                        .help("\(window.title), the fullest one")
                }
            } content: {
                ForEach(agents) { agent in row(agent) }
                if let issue = store.limitsIssue {
                    Label(issue, systemImage: "exclamationmark.triangle").font(.system(size: 10)).foregroundStyle(.orange)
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
            note("Grok Build (Cursor) does not store usage locally. Live limits would require reading its sign-in token, which is not done.")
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
                Text(window.title)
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
