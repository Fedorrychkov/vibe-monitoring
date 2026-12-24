import AppKit
import SwiftUI
import VibeMonitoringCore

extension SessionPhase {
    var color: Color {
        switch self {
        case .running: return .indigo
        case .completed: return .teal
        case .attention, .stale: return .orange
        case .interrupted, .unknown: return .secondary
        }
    }

    var symbol: String {
        switch self {
        case .running: return "bolt.fill"
        case .completed: return "checkmark.circle.fill"
        case .attention: return "hand.raised.fill"
        case .stale: return "clock"
        case .interrupted: return "pause.circle"
        case .unknown: return "questionmark.circle"
        }
    }
}

struct DashboardView: View {
    @ObservedObject var store: MonitorStore
    @ObservedObject private var layout: DashboardLayoutStore
    @ObservedObject private var control: AgentControlStore
    @Environment(\.openWindow) private var openWindow
    @State private var dashboardID = UUID()
    @State private var customizing = false
    @State private var showEntireSummary = false
    var popover = false

    init(store: MonitorStore, popover: Bool = false) {
        self.store = store
        self.popover = popover
        layout = store.layout
        control = store.control
    }

    private var versionLabel: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        return build.map { "v\(version) (\($0))" } ?? "v\(version)"
    }

    private func returnSummary(_ sections: SessionSections) -> ReturnSummary? {
        guard store.focusedSession == nil, layout.layout.isVisible(.agents),
              store.showReturnSummary, let interval = store.returnInterval else { return nil }
        let pending = Set(control.pending.map(\.identity))
        let summary = ReturnSummary(interval: interval, sections: sections.excluding(pending)) { control.waitingSince($0) }
        return summary.items.isEmpty ? nil : summary
    }

    var body: some View {
        let sections = store.sections
        let summary = returnSummary(sections)
        let focus = store.focusedSession
        let selectedPrompt = control.pending.first { $0.identity == focus?.identity }
        let selected = focus.flatMap { sections.visibleRow(for: $0.identity) }
        let promoted = summary?.visibleItems(expanded: showEntireSummary).map(\.id) ?? selected.map { [$0.id] } ?? []
        let remaining = sections.excluding(Set(promoted))
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "waveform.path.ecg").font(.system(size: 17, weight: .semibold)).foregroundStyle(.indigo)
                DashboardHeadline(sections: sections, vpn: store.vpn)
                Spacer(minLength: 4)
                if store.isDemo {
                    Text("DEMO").font(.system(size: 9, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 7).padding(.vertical, 3).background(.secondary.opacity(0.10), in: Capsule())
                }
                if customizing {
                    Button("Done") { customizing = false }.font(.caption)
                } else {
                    Button {
                        store.diagnostics.select(selected?.session ?? sections.waiting.first?.session ?? sections.working.first?.session)
                        NSApp.activate(ignoringOtherApps: true)
                        openWindow(id: "agent-diagnostics")
                    } label: {
                        Image(systemName: "stethoscope").foregroundStyle(store.load.findings.isEmpty ? Color.secondary : .orange)
                    }
                    .buttonStyle(.borderless).help("Agent diagnostics and process review").accessibilityLabel("Agent diagnostics")
                    Button { layout.showGuide() } label: { Image(systemName: "questionmark.circle") }
                        .buttonStyle(.borderless).help("Show panel guide").accessibilityLabel("Show panel guide")
                    Button { customizing = true } label: { Image(systemName: "slider.horizontal.3") }
                        .buttonStyle(.borderless).help("Choose, hide and reorder blocks").accessibilityLabel("Customize panel")
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 14)

            if let issue = store.snapshot.issue {
                Label(issue, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                    .padding(.horizontal, 20).padding(.bottom, 10)
            }

            if customizing {
                LayoutEditor(store: layout)
                    .onChange(of: layout.guide?.id) { if $0 != nil { customizing = false } }
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        VStack(spacing: 10) {
                            if let focus {
                                focusedCard(row: selected, prompt: selectedPrompt).id(focus.id)
                            }
                            ForEach(control.pending.filter { $0.id != selectedPrompt?.id }) { PermissionCard(request: $0, control: control) }
                            if !layout.layout.isVisible(.vpn) { HiddenVPNAlert(store: store.vpn, activeTurns: store.activeCount) }
                            if let summary {
                                ReturnSummaryView(summary: summary, select: { store.focusedSession = SessionFocus(identity: $0) },
                                                  dismiss: { store.returnInterval = nil }, showAll: $showEntireSummary)
                                    .id(summary.interval)
                                    .onAppear {
                                        if control.pending.isEmpty && !store.vpn.needsAttention {
                                            reader.scrollTo(summary.interval, anchor: .top)
                                        }
                                    }
                            }
                            if let guide = layout.guide {
                                PanelGuide(layout: layout, demo: store.isDemo, kind: guide.kind) {
                                    if !layout.layout.isVisible(.agents) { layout.layout.setVisible(.agents, true) }
                                    store.groupByProject = true
                                    layout.finishWelcome()
                                    DispatchQueue.main.async { reader.scrollTo(DashboardBlock.agents, anchor: .top) }
                                }
                                .id(guide.id)
                            }
                            ForEach(layout.layout.visible) { block in
                                view(block, sections: remaining, promoted: !promoted.isEmpty).id(block).contextMenu { blockMenu(block) }
                            }
                            if layout.layout.visible.isEmpty {
                                Text("All blocks are hidden.").font(.caption).foregroundStyle(.secondary).padding(.vertical, 36)
                            }
                        }.padding(.horizontal, 20).padding(.bottom, 16)
                    }
                    .onChange(of: layout.guide?.id) { id in
                        if let id { reader.scrollTo(id, anchor: .top) }
                    }
                    .onChange(of: store.focusedSession?.id) { id in
                        if let id { reader.scrollTo(id, anchor: .top) }
                    }
                }
            }

            footer
        }
        .frame(minWidth: 420, idealWidth: 440, maxWidth: .infinity)
        .frame(height: popover ? 650 : nil)
        .onChange(of: store.focusedSession?.id) { id in
            if id != nil { customizing = false }
        }
        .onChange(of: store.returnInterval) { _ in showEntireSummary = false }
        .onAppear { store.openDashboards.insert(dashboardID) }
        .onDisappear { store.openDashboards.remove(dashboardID) }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func focusedCard(row: SessionSections.Row?, prompt: ClaudePermissionRequest?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label("Selected session", systemImage: "scope").font(.caption.bold()).foregroundStyle(.indigo)
                Spacer()
                Button("Done") { store.focusedSession = nil }.font(.caption).buttonStyle(.borderless)
            }
            if let prompt {
                PermissionCard(request: prompt, control: control).id(prompt.id)
            } else if layout.layout.isVisible(.agents), let row {
                SessionRow(row: row, load: store.load.report?.sessions[row.id], store: store,
                           layout: layout, control: control, inspector: true)
            } else {
                Text("Session unavailable or hidden by your current filters.").font(.caption).foregroundStyle(.secondary)
            }
        }.padding(.horizontal, 14).padding(.vertical, 10).cardBackground()
    }

    @ViewBuilder private func view(_ block: DashboardBlock, sections: SessionSections, promoted: Bool) -> some View {
        switch block {
        case .agents: AgentsBlock(store: store, layout: layout, sections: sections, promoted: promoted, compact: popover) { customizing = true }
        case .vpn: VPNView(store: store.vpn, activeTurns: store.activeCount)
        case .limits: LimitsCard(store: store)
        case .usageByModel: UsageByModel(store: store)
        case .load: ProcessLoadCard(store: store.load, layout: layout)
        case .quickping: QuickpingView(store: store.quickping, layout: layout)
        case .worktrees: WorktreeSummaryCard(store: store.worktrees)
        }
    }

    @ViewBuilder private func blockMenu(_ block: DashboardBlock) -> some View {
        Button("Move up") { layout.layout.step(block, up: true) }.disabled(!layout.layout.canStep(block, up: true))
        Button("Move down") { layout.layout.step(block, up: false) }.disabled(!layout.layout.canStep(block, up: false))
        Button("Hide \(block.title)") { layout.layout.setVisible(block, false) }
        Divider()
        Button("Customize panel…") { customizing = true }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Label(control.isActive ? "Agent replies on" : "Agents read only", systemImage: control.isActive ? "bubble.left.and.bubble.right" : "lock.shield").font(.caption2).foregroundStyle(.secondary)
                .help("Activity comes from local agent transcripts and databases. Some statuses are inferred; a quiet or crashed process may leave a stale signal.")
            Text(versionLabel).font(.caption2).foregroundStyle(.secondary).help("Application version and build")
            Spacer()
            Button { Task { await store.refresh(relist: true); await store.quickping.refresh() } } label: {
                Image(systemName: "arrow.clockwise")
            }.help("Refresh journals and Quickping")
            if popover {
                Button { NSApp.activate(ignoringOtherApps: true); openWindow(id: "dashboard") } label: {
                    Label("Dashboard", systemImage: "arrow.up.left.and.arrow.down.right")
                        .font(.caption.weight(.medium)).fixedSize()
                }.foregroundStyle(.indigo).help("Open dashboard").accessibilityLabel("Open dashboard")
            }
            Button { NSApp.activate(ignoringOtherApps: true); openWindow(id: "preferences") } label: {
                Image(systemName: "gearshape")
            }.help("Settings")
            if layout.layout.vpnAvailable {
                Menu {
                    Button("Quit · keep current network mode") { NSApp.terminate(nil) }
                    Button("Quit and allow direct Internet…") {
                        VPNActionConfirmation.perform("Quit and allow direct Internet", direct: true, activeTurns: store.activeCount) {
                            store.vpn.allowDirect(quit: true)
                        }
                    }.disabled(store.vpn.busy || !store.vpn.networkLock.ready)
                } label: { Image(systemName: "power") }.menuStyle(.borderlessButton).fixedSize().help("Quit and network access options")
            } else {
                Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }
                    .help("Quit VibeMonitoring").accessibilityLabel("Quit VibeMonitoring")
            }
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 20).padding(.vertical, 10).background(.secondary.opacity(0.04))
    }
}

/// The whole state in one line: who waits for the user, who works, whether protection holds.
private struct DashboardHeadline: View {
    let sections: SessionSections
    @ObservedObject var vpn: VPNStore

    var body: some View {
        HStack(spacing: 6) {
            if !sections.waiting.isEmpty {
                Text(sections.waiting.count == 1 ? "1 needs you" : "\(sections.waiting.count) need you").foregroundStyle(.orange)
                dot
            }
            Text(sections.working.isEmpty ? "No agents working" : "\(sections.working.count) working")
                .foregroundStyle(sections.working.isEmpty ? .secondary : .primary)
            if let (title, color) = protection {
                dot
                Text(title).foregroundStyle(color).help(vpn.statusTitle)
            }
        }
        .font(.system(size: 13, weight: .semibold, design: .rounded)).lineLimit(1)
    }

    private var dot: some View { Text("·").foregroundStyle(.tertiary) }

    private var protection: (String, Color)? {
        if vpn.reconnecting { return ("VPN reconnecting", .orange) }
        if vpn.networkLock.locked && !vpn.requested { return ("Network locked", .red) }
        if vpn.needsAttention { return ("VPN problem", .red) }
        switch vpn.state {
        case .connected: return ("VPN on", .green)
        case .connecting: return ("VPN connecting", .orange)
        default: return vpn.subscription == nil ? nil : ("VPN off", .secondary)
        }
    }
}

private struct HiddenVPNAlert: View {
    @ObservedObject var store: VPNStore
    var activeTurns: Int

    var body: some View {
        if store.needsAttention {
            if store.engineAvailable || store.demo {
                VPNView(store: store, activeTurns: activeTurns)
            } else {
                Label("Protection was requested. Open the VPN edition to check VPN and Network Lock status.",
                      systemImage: "exclamationmark.shield.fill")
                    .font(.callout).foregroundStyle(.orange).padding(12).cardBackground()
            }
        }
    }
}

private struct AgentsBlock: View {
    @ObservedObject var store: MonitorStore
    @ObservedObject var layout: DashboardLayoutStore
    let sections: SessionSections
    let promoted: Bool
    let compact: Bool
    let customize: () -> Void
    @State private var showsAll = false
    private var projects: Bool { store.groupByProject }

    private static let recentLimit = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(promoted && sections.waiting.isEmpty && sections.working.isEmpty && sections.recent.isEmpty
                     ? "No other sessions" : (promoted ? "Other sessions" : "Agents")).font(.system(size: 12, weight: .semibold))
                Spacer(minLength: 3)
                Picker("Group sessions", selection: $store.groupByProject) {
                    Text("Status").tag(false)
                    Text("Projects").tag(true)
                }
                .labelsHidden().pickerStyle(.segmented).controlSize(.small).fixedSize()
                Menu {
                    Picker("Agent", selection: $store.agentFilter) {
                        Text("All agents").tag(AgentKind?.none)
                        ForEach(AgentKind.allCases.filter { store.enabledAgents.contains($0) }) { agent in
                            Text(agent.title).tag(AgentKind?.some(agent))
                        }
                    }.pickerStyle(.inline)
                    Toggle("Show finished", isOn: $store.showFinished)
                } label: {
                    Image(systemName: store.agentFilter == nil && store.showFinished
                          ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help("Filter agents").accessibilityLabel("Filter agents")
            }

            if let agent = store.agentFilter {
                Button { store.agentFilter = nil } label: {
                    Label("Only \(agent.title)", systemImage: "xmark.circle.fill")
                }.font(.caption).buttonStyle(.borderless).help("Show all agents")
            }

            if !promoted && sections.waiting.isEmpty && sections.working.isEmpty && sections.recent.isEmpty && sections.mutedCount == 0 {
                VStack(spacing: 6) {
                    Text("No sessions to show").font(.system(size: 12, weight: .semibold))
                    Text(store.enabledAgents.isEmpty ? "All agents are turned off in Settings."
                         : "Start a local Codex, Claude Code or Cursor agent session, or check agent settings.")
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }.frame(maxWidth: .infinity).padding(.vertical, 20)
            }
            if projects {
                ProjectList(store: store, worktrees: store.worktrees, sections: sections, compact: compact)
            } else {
                group("Needs you", sections.waiting)
                group("Working", sections.working)
                group("Recent", showsAll ? sections.recent : sections.recent(limit: Self.recentLimit))
            }
            let more = projects ? 0 : sections.recent.count - sections.recent(limit: Self.recentLimit).count
            if more > 0 || sections.mutedCount > 0 {
                HStack {
                    if more > 0 {
                        Button(showsAll ? "Show fewer" : "Show \(more) more") { showsAll.toggle() }
                    }
                    Spacer()
                    if sections.mutedCount > 0 {
                        Button("\(sections.mutedCount) hidden" + (sections.mutedActive > 0 ? " · \(sections.mutedActive) active" : ""), action: customize)
                            .foregroundStyle(sections.mutedActive > 0 ? .primary : .secondary).help("Manage hidden projects and sessions")
                    }
                }.buttonStyle(.borderless).font(.caption)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground()
    }

    @ViewBuilder private func group(_ title: String, _ rows: [SessionSections.Row]) -> some View {
        if !rows.isEmpty {
            Text(title).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary).padding(.top, 2)
            LazyVStack(spacing: 0) {
                ForEach(rows) { row in
                    SessionRow(row: row, load: store.load.report?.sessions[row.id], store: store, layout: layout, control: store.control)
                }
            }
        }
    }
}

/// Two short lines; everything else opens on click.
struct SessionRow: View {
    @Environment(\.openWindow) private var openWindow
    let row: SessionSections.Row
    let load: LoadGroup?
    @ObservedObject var store: MonitorStore
    @ObservedObject var layout: DashboardLayoutStore
    @ObservedObject var control: AgentControlStore

    var inspector = false
    var inProject = false
    @State private var inspectorOpen = true
    private var session: CodexSession { row.session }
    private var expanded: Bool { inspector ? inspectorOpen : layout.openSessions.contains(row.id) }
    private var target: AgentControlStore.Target? { control.target(for: session, load: store.load.report) }

    private func open() { control.open(session, load: store.load.report, codexHome: store.codexHome) }
    private func diagnose() {
        store.diagnostics.select(session)
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "agent-diagnostics")
    }
    /// A long build writes nothing to the journal; a busy agent process still means the turn is running.
    private var busyWithoutSignal: Bool { row.phase == .running && session.displayPhase() == .stale }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 4) {
                Button {
                    if inspector { inspectorOpen.toggle() }
                    else { layout.openSessions.formSymmetricDifference([row.id]) }
                } label: { headline.contentShape(Rectangle()) }
                    .buttonStyle(.plain).accessibilityHint(expanded ? "Hides session details" : "Shows session details")
                if row.phase == .attention, let target {
                    Button("Open", action: open).controlSize(.small).help(target.title)
                }
                Menu { actions } label: { Image(systemName: "ellipsis").foregroundStyle(.secondary) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().foregroundStyle(.secondary)
                    .help("Open, pin or hide").accessibilityLabel("Actions for \(session.projectName)")
            }
            if expanded { details.padding(.leading, 26) }
            if let note = control.notes[row.id] {
                Text(note).font(.system(size: 10)).foregroundStyle(.secondary).padding(.leading, 26)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }
        .font(.caption).padding(.vertical, 6)
        .contextMenu { actions }
    }

    private var headline: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: row.phase.symbol).font(.system(size: 11)).foregroundStyle(row.phase.color).frame(width: 18)
                .help(row.phase.title)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(inProject ? agentTitle : session.projectName).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    if inProject {
                        Text(session.shortID).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                    }
                    if row.isPinned { Image(systemName: "pin.fill").font(.system(size: 8)).foregroundStyle(.secondary).accessibilityLabel("Pinned") }
                    Spacer(minLength: 4)
                    if let date = session.statusTimestamp {
                        Text(Self.age(date)).monospacedDigit().help(date.formatted(date: .abbreviated, time: .standard))
                            .font(.system(size: 10)).foregroundStyle(.secondary).fixedSize()
                    }
                }
                Text(subtitle).font(.system(size: 10)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            }
        }
    }

    private var agentTitle: String { session.claudeRoute == .team ? "TeamClaude · T3 Code" : session.agent.title }

    private var subtitle: String {
        var parts = [inProject ? row.phase.title : agentTitle]
        if row.phase == .running, let matches = store.teamActivity?.candidates(for: session), !matches.isEmpty {
            parts.append(matches.count == 1 ? "Possible · \(matches[0])" : "\(matches.count) possible accounts")
        }
        if !inProject && ![.running, .completed].contains(row.phase) { parts.append(row.phase.title) }
        if session.activeSubagentCount > 0 {
            parts.append(session.activeSubagentCount == 1 ? "1 subagent" : "\(session.activeSubagentCount) subagents")
        }
        if let load, load.cpu >= 10 {
            parts.append("Mac CPU \(load.macCPUText(cores: store.load.report?.snapshot.cores ?? 0))")
            if let name = load.busiest.first { parts.append(name) }
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var details: some View {
        VStack(alignment: .leading, spacing: 5) {
            LabeledContent("Status", value: row.phase.title + (busyWithoutSignal ? ", no journal writes" : ""))
            LabeledContent("Source", value: session.claudeRoute == .team ? "TeamClaude · T3 Code" : session.origin ?? session.agent.title)
            if session.claudeRoute == .team, row.phase == .running {
                Text("Possible accounts match the model and time in the shared pool. The service does not identify this request.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            LabeledContent("Model", value: session.model ?? "Not in recent events")
            LabeledContent("Session", value: session.shortID)
            Button("Diagnose session…", action: diagnose).buttonStyle(.plain).foregroundStyle(.tint)
            if let duration = session.turnDuration {
                LabeledContent("Turn duration", value: Duration.seconds(duration).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated)))
            }
            if let load {
                let macCPU = load.macCPUText(cores: store.load.report?.snapshot.cores ?? 0)
                LabeledContent("Load", value: (["\(load.cpuText) of one core", "\(macCPU) Mac CPU", load.memoryText] + load.busiest).joined(separator: " · "))
                    .help(load.isApproximate
                          ? "Estimated attribution: multiple sessions or agents share this project. This load does not change the session status."
                          : "Agent process and everything it started. CPU is a percentage of one core, averaged over about 10 seconds.")
            }
            if let usage = session.usage {
                LabeledContent("Tokens", value: "in \(compact(usage.input)) · cache \(compact(usage.cachedInput)) · out \(compact(usage.output))")
                    .help("\(session.usageCaption): \(usage.total.formatted()) tokens. Cached input is part of input; reasoning is part of output. These counters are not a bill.")
            }
            if session.agent == .codex || session.agent == .claude, session.usage != nil {
                ModelUsageView(summary: UsageSummary([session]), title: "By model")
                if session.agent == .codex, session.isPartialHistory, !store.isDemo, !session.readFullBreakdown,
                   session.modelBreakdown["Unattributed"] != nil {
                    Button(store.loadingModels == session.id ? "Reading journal…" : "Read full model breakdown") {
                        store.loadEarlierModels([session.id])
                    }.buttonStyle(.plain).foregroundStyle(.tint).disabled(store.loadingModels != nil)
                        .help("Read earlier token records in this thread once. Large journals may take a while.")
                    if store.modelReadErrors.contains(session.id) { Text("Journal changed or unavailable. Try again.").foregroundStyle(.orange) }
                } else if session.modelBreakdown["Unattributed"] != nil {
                    Text("Some token records have no model.").foregroundStyle(.secondary)
                }
            } else if session.agent == .cursor {
                Text("No model or token counts in the local transcript.").foregroundStyle(.secondary)
            }
            HStack(spacing: 14) {
                if let target { Button(target.title, action: open).disabled(control.busy.contains(row.id)) }
                if let path = session.projectPath {
                    Button("Open project folder") { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
                        .disabled(!FileManager.default.fileExists(atPath: path))
                }
            }.buttonStyle(.plain).foregroundStyle(.tint)
            if control.codexMessages, session.agent == .codex { message }
        }.font(.system(size: 11))
    }

    private var message: some View {
        HStack(alignment: .bottom, spacing: 6) {
            TextField(session.phase == .running ? "Message for the running turn" : "Message to continue this session",
                      text: Binding(get: { control.drafts[row.id] ?? "" }, set: { control.drafts[row.id] = $0 }), axis: .vertical)
                .textFieldStyle(.roundedBorder).lineLimit(1...5)
            Button("Send") { control.send(to: session, codexHome: store.codexHome) }
                .disabled(control.busy.contains(row.id) || (control.drafts[row.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }.controlSize(.small)
    }

    @ViewBuilder private var actions: some View {
        Button("Open session", action: open).disabled(target == nil || control.busy.contains(row.id))
        Button("Diagnose session…", action: diagnose)
        Divider()
        if let project = session.projectKey { toggles("project", project) }
        toggles("session", session.sessionKey)
    }

    @ViewBuilder private func toggles(_ name: String, _ key: String) -> some View {
        let pinned = layout.layout.pinned.contains(key)
        Button(pinned ? "Unpin \(name)" : "Pin \(name)") { layout.layout.setPinned(key, !pinned) }
        Button("Hide \(name)") { layout.layout.setMuted(key, true) }
    }

    private static func age(_ date: Date) -> String {
        let seconds = max(0, Int(Date().timeIntervalSince(date)))
        switch seconds {
        case ..<60: return "\(seconds)s"
        case ..<3_600: return "\(seconds / 60)m"
        case ..<86_400: return "\(seconds / 3_600)h"
        default: return "\(seconds / 86_400)d"
        }
    }

    private func compact(_ value: Int64) -> String { value.formatted(.number.notation(.compactName)) }
}

extension CodexSession {
    var usageCaption: String {
        switch agent {
        case .codex: return "Recorded thread totals"
        // Claude Code records per-message usage; a bounded tail sums only the recent part.
        case .claude: return isPartialHistory && !hasCostSnapshot ? "Totals from the recent transcript tail" : "Recorded session totals"
        case .cursor, .opencode, .cline: return "Recorded totals"
        // Per-response usage summed over the part of the chat that was read.
        case .gemini, .qwen: return isPartialHistory ? "Totals from the recent chat tail" : "Recorded session totals"
        }
    }
}

@MainActor
enum DemoPreview {
    static func writeWelcome(to path: String) throws { try writeGuide(.welcome, to: path) }
    static func writeUpgrade(to path: String) throws { try writeGuide(.whatsNew, to: path) }

    private static func writeGuide(_ kind: PanelIntroduction, to path: String) throws {
        let monitor = MonitorStore(demo: true, startPolling: false)
        monitor.vpn.failover = .none
        monitor.layout.layout.vpnAvailable = VPNStore.includesVPN
        monitor.layout.guide = .init(kind: kind)
        try render(DashboardView(store: monitor, popover: true), size: NSSize(width: 440, height: 650), to: path)
    }

    static func writeDashboard(to path: String) throws {
        let monitor = MonitorStore(demo: true, startPolling: false)
        monitor.refreshClaudeLimits()
        try render(DashboardView(store: monitor, popover: true), size: NSSize(width: 440, height: 650), to: path)
    }

    /// The README image: every block open.
    static func write(to path: String) throws {
        let monitor = MonitorStore(demo: true, startPolling: false)
        monitor.refreshClaudeLimits()
        for block in [DashboardBlock.limits, .load, .quickping] { monitor.layout.layout.setExpanded(block, true) }
        try render(DashboardView(store: monitor), size: NSSize(width: 460, height: 1_360), to: path)
    }

    static func writeControl(to path: String) throws {
        let monitor = MonitorStore(demo: true, startPolling: false)
        monitor.control.showDemoRequest()
        monitor.control.codexMessages = true
        monitor.layout.openSessions = ["codex:demo-active"]
        try render(DashboardView(store: monitor, popover: true), size: NSSize(width: 440, height: 760), to: path)
    }

    static func writeSettings(to path: String) throws {
        let monitor = MonitorStore(demo: true, startPolling: false)
        monitor.layout.layout.vpnAvailable = VPNStore.includesVPN
        let view = PreferencesView(store: monitor, control: monitor.control, worktrees: monitor.worktrees, load: monitor.load)
            .defaultAppStorage(UserDefaults(suiteName: UUID().uuidString)!)
        try render(view, size: NSSize(width: 594, height: 634), to: path)
    }

    static func writeLayout(to path: String) throws {
        let store = DashboardLayoutStore(demo: true)
        store.layout.setVisible(.worktrees, false)
        store.layout.setMuted("project:/demo/projects/asset-kit", true)
        try render(LayoutEditor(store: store), size: NSSize(width: 440, height: 480), to: path)
    }
}
