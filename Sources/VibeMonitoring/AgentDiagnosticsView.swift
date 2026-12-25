import AppKit
import SwiftUI
import VibeMonitoringCore

@MainActor
final class AgentDiagnosticStore: ObservableObject {
    @Published private(set) var sessionID: String?
    @Published private(set) var endpoint: AgentEndpoint?
    @Published private(set) var result: AgentProbe?
    @Published private(set) var running = false
    private var task: Task<Void, Never>?

    func select(_ session: CodexSession?) {
        sessionID = session?.identity
        choose(session.flatMap { AgentEndpoint.suggested(for: $0.agent) })
    }

    func choose(_ value: AgentEndpoint?) {
        cancel()
        endpoint = value
        result = nil
    }

    func cancel() {
        task?.cancel()
        task = nil
        running = false
    }

    func run() {
        guard !running, let endpoint else { return }
        result = nil
        running = true
        task = Task { [weak self] in
            let result = try? await AgentProbe.run(endpoint)
            guard !Task.isCancelled, self?.endpoint == endpoint else { return }
            self?.result = result
            self?.running = false
            self?.task = nil
        }
    }

    func showDemo() {
        choose(.chatGPT)
        result = .demo()
    }
}

struct AgentDiagnosticsView: View {
    @ObservedObject var store: MonitorStore
    @ObservedObject private var checks: AgentDiagnosticStore
    @ObservedObject private var control: AgentControlStore
    @ObservedObject private var layout: DashboardLayoutStore

    init(store: MonitorStore) {
        self.store = store
        checks = store.diagnostics
        control = store.control
        layout = store.layout
    }

    var body: some View {
        let sections = store.sections
        let rows = sections.waiting + sections.working + sections.recent
        let selected = rows.first { $0.id == checks.sessionID }
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Label("Agent diagnostics", systemImage: "stethoscope").font(.title3.bold())
                    Spacer()
                    if store.isDemo { Text("DEMO").font(.caption.bold()).foregroundStyle(.secondary) }
                }
                VStack(alignment: .leading, spacing: 9) {
                    Picker("Session", selection: Binding(get: { selected?.id }, set: { id in
                        checks.select(rows.first { $0.id == id }?.session)
                    })) {
                        Text("Network only").tag(String?.none)
                        ForEach(rows) { row in
                            Text("\(row.session.projectName) · \(row.session.agent.title) · \(row.session.shortID)").tag(Optional(row.id))
                        }
                    }
                    if let selected {
                        Divider()
                        local(selected)
                    } else if checks.sessionID != nil {
                        note("The selected session is hidden or no longer available.")
                    }
                }
                .padding(14).cardBackground()
                network
                ProcessReview(store: store)
            }.padding(18)
        }
        .onDisappear { checks.cancel() }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    @ViewBuilder private func local(_ row: SessionSections.Row) -> some View {
        let session = row.session
        HStack {
            Label(row.phase.title, systemImage: row.phase.symbol).foregroundStyle(row.phase.color)
            Spacer()
            if let date = session.lastActivity {
                Text("Journal · \(date.formatted(date: .abbreviated, time: .standard))").foregroundStyle(.secondary)
            }
        }.font(.caption)
        if !store.load.enabled {
            line("Process", "Load monitoring is off")
        } else if let report = store.load.report, (0...15).contains(Date().timeIntervalSince(report.snapshot.sampledAt)) {
            if let match = report.sessions[row.id], let root = report.sessionProcesses[row.id]?.first {
                line("Process", "PID \(root.pid) · \(match.macCPUText(cores: report.snapshot.cores)) Mac CPU · \(match.memoryText)")
                note(match.isApproximate ? "Several sessions or processes share this folder. This match is approximate." :
                     "Matched by agent and folder. Totals include its child processes.")
            } else {
                let count = report.unmatched.filter { $0.agent == session.agent }.count
                line("Process", count == 0 ? "No matching CLI observed" : "No session match · \(count) unassigned agent processes below")
                note("A desktop app or a remote agent may still be working.")
            }
        } else { line("Process", "Waiting for a recent sample") }

        if session.agent == .claude && (session.claudeRoute == .team || (store.monitoringTeam && session.claudeRoute == .unavailable)) {
            if let report = store.teamReport, store.teamIssue == nil, !report.stale(), report.observedAt <= Date() {
                line("TeamClaude", "\(report.unflagged) of \(report.accounts.count) accounts unflagged · \(report.observedAt.formatted(date: .omitted, time: .standard))")
            } else { line("TeamClaude", "No current pool report") }
            note("The pool does not establish this session’s quota. The public check cannot test the TeamClaude gateway.")
        } else {
            quota(session)
            if session.agent == .claude && store.monitoringTeam {
                note("A direct Claude report may belong to another account. The TeamClaude gateway is outside this check.")
            }
        }
        if control.isWaiting(session) || row.phase == .attention {
            note("This session is waiting for input. Review its request before investigating connectivity.")
        }
    }

    @ViewBuilder private func quota(_ session: CodexSession) -> some View {
        let windows = [session.primaryWindow, session.secondaryWindow].compactMap { $0 }
        let sessionQuota = session.agent == .codex && !windows.isEmpty && session.limitsObservedAt != nil
        let fallback = session.agent == .codex ? store.codexLimits : (session.agent == .claude ? store.claudeLimits : nil)
        let report = sessionQuota ? AgentLimitReport(agent: .codex, windows: windows, observedAt: session.limitsObservedAt) : fallback
        switch DiagnosticQuota.evaluate(report, at: Date()) {
        case .unknown: line("Quota", "No local report")
        case .reset: line("Quota", "Window reset since the report")
        case .stale: line("Quota", "Report older than 15 minutes or clock changed")
        case let .reported(used, label, reset):
            let time = reset.map { " · resets " + $0.formatted(date: .abbreviated, time: .shortened) } ?? ""
            line("Quota", "\(label) · \(used.formatted(.number.precision(.fractionLength(0...1))))% used" + time, warning: used >= 100)
            if let date = report?.observedAt {
                if sessionQuota {
                    note("Reported in this session at \(date.formatted(date: .omitted, time: .standard)).")
                } else {
                    note("Latest local \(session.agent.title) report at \(date.formatted(date: .omitted, time: .standard)). It may cover a different session.")
                }
            }
        }
    }

    private var network: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("Public network check", systemImage: "network").font(.headline)
                Spacer()
                if let result = checks.result {
                    Text(result.checked, style: .time).foregroundStyle(.secondary).font(.caption)
                    if Date().timeIntervalSince(result.checked) >= 300 { Text("Stale").font(.caption).foregroundStyle(Color.attention) }
                }
            }
            HStack {
                Picker("Destination", selection: Binding(get: { checks.endpoint }, set: checks.choose)) {
                    Text("Choose a public endpoint").tag(AgentEndpoint?.none)
                    ForEach(AgentEndpoint.allCases) { endpoint in
                        Text("\(endpoint.title) · \(endpoint.rawValue)").tag(Optional(endpoint))
                    }
                }.labelsHidden().disabled(checks.running || store.isDemo)
                if checks.running {
                    ProgressView().controlSize(.small)
                    Button("Cancel") { checks.cancel() }
                } else {
                    Button("Run check") { checks.run() }.buttonStyle(.borderedProminent)
                        .disabled(store.isDemo || checks.endpoint == nil)
                }
            }
            if let endpoint = checks.endpoint {
                if let result = checks.result {
                    Divider()
                    results(result)
                } else {
                    let status = endpoint.automaticStatus ? " and reads \(endpoint.statusHost)" : ""
                    note("Checks system DNS, sends an unauthenticated HEAD to \(endpoint.probeURL)\(status). No prompts, API keys or model calls.")
                }
                HStack {
                    note("Uses this Mac’s current route. Agent-specific proxies may differ.")
                    Spacer()
                    if let url = URL(string: "https://\(endpoint.statusHost)/") {
                        Link("Status page ↗", destination: url).font(.caption)
                    }
                }
            } else {
                note("Choose a reference service. The actual provider may depend on the agent’s configuration.")
            }
        }.padding(14).cardBackground()
    }

    @ViewBuilder private func results(_ result: AgentProbe) -> some View {
        line("System DNS", (result.dnsResolved ? "Resolved" : "No result") + " · \(result.dnsMilliseconds) ms", warning: !result.dnsResolved)
        let http = result.http
        let outcome = AgentProbe.HTTPOutcome(status: http.status)
        let label = http.status.map { "HTTP \($0)" } ?? "No response"
        line("HTTPS", "\(label) · \(http.milliseconds) ms", warning: [.noResponse, .serverError, .throttled].contains(outcome))
        if let detail = http.detail { note(detail) }
        switch result.provider {
        case .operational: line("Provider", "Tracked components operational")
        case .disrupted(let name): line("Provider", "Incident · " + name, warning: true)
        case .maintenance(let name): line("Provider", "Maintenance · " + name, warning: true)
        case .unknown: line("Provider", "No verified status report")
        case .manual: line("Provider", "Check the status page manually")
        }
        note(hint(result)).padding(8).frame(maxWidth: .infinity, alignment: .leading)
            .background(.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
    }

    private func hint(_ result: AgentProbe) -> String {
        if !result.dnsResolved {
            return result.http.status == nil ? "Check DNS and connectivity on the current network. Then retry." :
                "HTTPS replied despite the failed system lookup. A proxy or cached address may be in use."
        }
        switch AgentProbe.HTTPOutcome(status: result.http.status) {
        case .noResponse: return "DNS worked. Check the last connection phase and compare with another network or proxy."
        case .serverError: return "The server or an intermediary returned an error. Check provider incidents and retry later."
        case .restricted: return "HTTPS responded. The server denied the request without credentials. Your sign-in and plan were not tested."
        case .throttled: return "The check was rate limited. Check the agent’s own quota report separately."
        case .redirected: return "The server redirected the request. The check stopped before following the redirect."
        case .reached, .otherResponse: return "HTTPS responded. This only tests the public address. It cannot verify authentication, streaming or a model response."
        }
    }

    private func line(_ label: String, _ detail: String, warning: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label).foregroundStyle(.secondary).frame(width: 86, alignment: .leading)
            Text(detail).foregroundStyle(warning ? Color.orange : .primary).fixedSize(horizontal: false, vertical: true)
        }.font(.system(size: 12)).monospacedDigit()
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

private struct ProcessReview: View {
    @ObservedObject var store: MonitorStore

    var body: some View {
        let findings = store.isDemo ? [DemoData.processFinding()] : store.load.findings
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("Processes to review", systemImage: "cpu").font(.headline)
                Spacer()
                Button("Activity Monitor ↗") {
                    if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.ActivityMonitor") {
                        NSWorkspace.shared.open(app)
                    }
                }.controlSize(.small).disabled(store.isDemo)
            }
            if !store.load.enabled && !store.isDemo {
                Text("Turn on Load in Settings → Agents to observe local processes.").font(.caption)
            } else if !store.isDemo && !(0...15).contains(Date().timeIntervalSince(store.load.report?.snapshot.sampledAt ?? .distantPast)) {
                Text("Waiting for a recent sample.").font(.caption)
            } else {
                if findings.isEmpty {
                    Text("No matching processes to review right now.").font(.caption)
                }
                ForEach(findings) { finding in
                    Divider()
                    entry(finding)
                }
                if let report = store.load.report {
                    let trees = report.unmatched.filter { store.enabledAgents.contains($0.agent) }
                    if !trees.isEmpty { unassigned(trees, cores: report.snapshot.cores) }
                }
                Text("Checks for long gaps in journal updates and sustained resource use. Servers and builds can be intentional. No processes are stopped.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(14).cardBackground()
    }

    private func unassigned(_ trees: [ProcessLoadReport.UnmatchedTree], cores: Int) -> some View {
        DisclosureGroup("Unassigned agent processes (\(trees.count))") {
            VStack(alignment: .leading, spacing: 7) {
                Text("No reliable project match. Expand to see the process and its children.").foregroundStyle(.secondary)
                ForEach(trees.sorted { $0.id < $1.id }) { tree in
                    DisclosureGroup {
                        ForEach(tree.members, id: \.pid) { member in
                            HStack {
                                Text(verbatim: member.executable).lineLimit(1).truncationMode(.middle)
                                Text("PID \(String(member.pid))").textSelection(.enabled)
                                Spacer()
                                Text(member.cpu.map { "\(Int($0.rounded()))% of 1 core" } ?? "Measuring…")
                                Text(ByteCountFormatter.string(fromByteCount: Int64(clamping: member.memory), countStyle: .memory))
                            }.foregroundStyle(.secondary).padding(.leading, 14)
                        }
                    } label: {
                        HStack {
                            Text("\(tree.agent.title) · PID \(String(tree.id))")
                            Spacer()
                            Text("\(tree.load.macCPUText(cores: cores)) Mac CPU · \(tree.load.memoryText)")
                        }
                    }
                }
            }.padding(.top, 5)
        }.font(.system(size: 11)).monospacedDigit()
    }

    private func entry(_ finding: ProcessFinding) -> some View {
        let process = finding.process
        let cpu = process.cpu.map { $0.formatted(.number.precision(.fractionLength(0...1))) + "% of 1 core" } ?? "CPU unknown"
        let memory = ByteCountFormatter.string(fromByteCount: Int64(clamping: process.memory), countStyle: .memory)
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(verbatim: process.executable).fontWeight(.semibold).lineLimit(1)
                Text("PID \(String(process.pid))").foregroundStyle(.secondary).textSelection(.enabled)
                Spacer()
                Text("\(cpu) · \(memory)").monospacedDigit()
            }
            HStack(spacing: 4) {
                switch finding.reason {
                case .quietTurn: Text("Low CPU · no journal activity for 10+ min")
                case .busyWithoutUpdates: Text("High CPU · no journal activity for 10+ min")
                case .cpuAfterTurn: Text("High CPU after turn ended")
                case .memoryAfterTurn: Text("High memory after turn ended")
                case .sustainedCPU: Text("High CPU for 10+ min")
                }
                Text("· since")
                Text(finding.since, style: .time)
            }.foregroundStyle(Color.attention).help(finding.lastSignal.map { "Last session signal · \($0.formatted())" } ?? "No session match")
            HStack {
                if let folder = finding.folder {
                    Button(finding.label) {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: folder, isDirectory: true)])
                    }.buttonStyle(.borderless).help(folder).disabled(store.isDemo)
                } else { Text(finding.label) }
                Text("·")
                switch finding.match {
                case .agentFolder: Text("Agent and folder match")
                case .child: Text("Observed child of the matched agent")
                case .formerChild: Text("Previously observed child · parent exited")
                case .unassigned: Text("Session unknown · workload may be intentional")
                }
            }.foregroundStyle(.secondary).lineLimit(1)
        }.font(.system(size: 11))
    }
}

extension DemoPreview {
    static func writeDiagnostics(to path: String) throws {
        let store = MonitorStore(demo: true, startPolling: false)
        store.diagnostics.select(store.snapshot.sessions.first)
        store.diagnostics.showDemo()
        try render(AgentDiagnosticsView(store: store), size: NSSize(width: 560, height: 720), to: path)
    }
}
