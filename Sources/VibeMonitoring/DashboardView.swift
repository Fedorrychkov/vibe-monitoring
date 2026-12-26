import AppKit
import SwiftUI
import VibeMonitoringCore

extension SessionPhase {
    var color: Color {
        switch self {
        case .running: return .indigo
        case .attention, .stale: return .attention
        case .completed, .interrupted, .unknown: return .secondary
        }
    }

    var symbol: String {
        switch self {
        case .running: return "bolt.fill"
        // Finished is not verified: a check mark is kept for passed CI.
        case .completed: return "circle"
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
    @State private var selection: String?
    @State private var work: WorkSelection
    @State private var stepIDs: [String] = []
    @ObservedObject private var worktrees: WorktreeStore
    @ObservedObject private var vpn: VPNStore
    var popover = false

    init(store: MonitorStore, popover: Bool = false, project: String? = nil) {
        self.store = store
        self.popover = popover
        let last = !popover && store.remembersProject ? UserDefaults.standard.string(forKey: "lastDashboardProject") : nil
        _work = State(initialValue: (project ?? last).map(WorkSelection.project) ?? .all)
        layout = store.layout
        control = store.control
        worktrees = store.worktrees
        vpn = store.vpn
    }

    var body: some View {
        let sections = store.sections
        // A request card names its session; the same row below it would count twice.
        let promoted = Set(control.pending.map(\.identity) + [store.focusedSession?.identity].compactMap { $0 })
        let list = work.board(sections, promoted: promoted)
        VStack(spacing: 0) {
            header(sections)
            if let issue = store.snapshot.issue {
                Label(issue, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(Color.attention)
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                    .padding(.horizontal, 20).padding(.bottom, 10)
            }
            if store.activeTab != .network { NetworkBanner(store: vpn, activeTurns: store.activeCount) { customizing = false; store.tab = .network } }
            if customizing {
                LayoutEditor(store: layout)
            } else {
                GeometryReader { space in
                    if !popover, space.size.width >= 860 {
                        WideDashboard(store: store, layout: layout, github: store.github, catalog: sections, sections: list, scope: work.scope, project: $work.project, selection: selection,
                                      cards: { cards(sections) }, block: { tab in blocks(tab, sections: list) })
                    } else {
                        VStack(spacing: 0) {
                            page(sections: sections, list: list)
                            PanelTabs(store: store, layout: layout)
                        }
                    }
                }
            }
        }
        .frame(minWidth: 420, idealWidth: 440, maxWidth: .infinity)
        .frame(height: popover ? 650 : nil)
        .background(PanelKeys { key in handle(key, sections: list) })
        .onPreferenceChange(PanelRows.self) { ids in
            stepIDs = ids
            if let selection, !ids.contains(selection) { self.selection = nil }
        }
        .onChange(of: work.scope) { _ in selection = nil }
        .onChange(of: store.workspace.home.counts) { enabled in if !enabled { work.scope = nil } }
        .onChange(of: work.project) { value in
            selection = nil
            if !popover, store.remembersProject { UserDefaults.standard.set(value, forKey: "lastDashboardProject") }
        }
        .onChange(of: store.activeTab) { _ in selection = nil }
        .onChange(of: layout.guide?.id) { id in
            guard id != nil else { return }
            customizing = false
            selection = nil
            store.tab = .work
        }
        .onChange(of: store.focusedSession?.id) { id in
            guard id != nil else { return }
            selection = nil
            customizing = false
            work = .all
            store.tab = .work
        }
        .onAppear { store.openDashboards.insert(dashboardID) }
        .onDisappear { store.openDashboards.remove(dashboardID) }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: - Parts

    private func page(sections: SessionSections, list: SessionSections) -> some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(spacing: 10) {
                    if store.activeTab == .work { cards(sections) }
                    blocks(store.activeTab, sections: list)
                }.padding(.horizontal, 20).padding(.bottom, 16)
            }
            .onChange(of: layout.guide?.id) { id in
                if let id { DispatchQueue.main.async { reader.scrollTo(id, anchor: .top) } }
            }
            .onChange(of: store.focusedSession?.id) { id in
                if let id { DispatchQueue.main.async { reader.scrollTo(id, anchor: .top) } }
            }
            .onChange(of: selection) { id in if let id { reader.scrollTo(id) } }
        }
    }

    /// Above everything else on the Work tab: what was asked or selected.
    @ViewBuilder private func cards(_ sections: SessionSections) -> some View {
        let focus = store.focusedSession
        let selectedPrompt = control.pending.first { $0.identity == focus?.identity }
        if let focus {
            focusedCard(row: sections.visibleRow(for: focus.identity), prompt: selectedPrompt).id(focus.id)
        }
        ForEach(control.pending.filter { $0.id != selectedPrompt?.id }) {
            PermissionCard(request: $0, control: control, title: title(of: $0, in: sections))
        }
        WorkspaceSummary(store: store, sections: sections, scope: $work.scope)
        if let guide = layout.guide {
            PanelGuide(layout: layout, demo: store.isDemo, kind: guide.kind).id(guide.id)
        }
    }

    private func title(of request: ClaudePermissionRequest, in sections: SessionSections) -> String? {
        sections.visibleRow(for: request.identity).flatMap { store.taskName(of: $0.session) }
    }

    @ViewBuilder private func blocks(_ tab: DashboardTab, sections: SessionSections) -> some View {
        if tab == .network, !layout.layout.isVisible(.vpn) { HiddenVPNAlert(store: store.vpn, activeTurns: store.activeCount) }
        let blocks = layout.layout.visible(in: tab)
        ForEach(blocks) { block in
            view(block, sections: sections).id(block).contextMenu { blockMenu(block) }
        }
        if blocks.isEmpty, tab == .work {
            Button("Agents are hidden · Customize…") { customizing = true }
                .buttonStyle(.borderless).font(.caption).padding(.vertical, 36)
        }
    }

    private func header(_ sections: SessionSections) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "waveform.path.ecg").font(.system(size: 17, weight: .semibold)).foregroundStyle(.indigo)
                .accessibilityHidden(true)
            if store.activeTab == .work && store.workspace.home.counts && !customizing {
                HStack(spacing: 8) {
                    Text("Work").font(.system(size: 17, weight: .semibold))
                    Text("\(sections.all.count) sessions").font(.callout).foregroundStyle(.secondary)
                }
            } else {
                DashboardHeadline(sections: sections, empty: store.snapshot.sessions.isEmpty)
            }
            Spacer(minLength: 4)
            if store.isDemo {
                Text("DEMO").font(.system(size: 9, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 7).padding(.vertical, 3).background(.secondary.opacity(0.10), in: Capsule())
            }
            if customizing {
                Button("Done") { customizing = false }.font(.caption)
            } else {
                if popover {
                    Button { openDashboard() } label: { Text("Dashboard").font(.caption.weight(.medium)) }
                        .buttonStyle(.borderless).foregroundStyle(.indigo).help("Open the dashboard (⌘D)")
                }
                PanelMenu(store: store, layout: layout, selected: sections.waiting.first?.session ?? sections.working.first?.session) {
                    customizing = true
                }
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
    }

    private func focusedCard(row: SessionSections.Row?, prompt: ClaudePermissionRequest?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label("Selected session", systemImage: "scope").font(.caption.bold()).foregroundStyle(.indigo)
                Spacer()
                Button("Done") { store.focusedSession = nil }.font(.caption).buttonStyle(.borderless)
            }
            if let prompt {
                PermissionCard(request: prompt, control: control, title: row.flatMap { store.taskName(of: $0.session) }).id(prompt.id)
            } else if layout.layout.isVisible(.agents), let row {
                SessionRow(row: row, load: store.load.report?.sessions[row.id], store: store,
                           layout: layout, control: control, inspector: true)
            } else {
                Text("Session unavailable or hidden by your current filters.").font(.caption).foregroundStyle(.secondary)
            }
        }.padding(.horizontal, 14).padding(.vertical, 10).cardBackground()
    }

    @ViewBuilder private func view(_ block: DashboardBlock, sections: SessionSections) -> some View {
        switch block {
        case .agents: WorkBlock(store: store, layout: layout, sections: sections, compact: popover, selection: selection) { customizing = true }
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

    // MARK: - Keyboard

    private func openDashboard() { NSApp.activate(ignoringOtherApps: true); openWindow(id: "dashboard") }

    private func handle(_ key: PanelKey, sections: SessionSections) -> Bool {
        switch key {
        case .dashboard:
            openDashboard()
            return true
        case .tab(let number):
            let tabs = store.visibleTabs
            guard tabs.indices.contains(number - 1) else { return false }
            customizing = false
            store.tab = tabs[number - 1]
            return true
        case .back:
            if customizing { customizing = false }
            else if selection != nil { selection = nil }
            else if store.focusedSession != nil { store.focusedSession = nil }
            else if store.activeTab != .work { store.tab = .work }
            else { return false }
            return true
        case .up, .down:
            guard store.activeTab == .work, !customizing, layout.layout.isVisible(.agents) else { return false }
            let ids = stepIDs
            guard !ids.isEmpty else { return false }
            var step = 1
            if case .up = key { step = -1 }
            let current = selection.flatMap { ids.firstIndex(of: $0) }
            selection = ids[current.map { min(max(0, $0 + step), ids.count - 1) } ?? (step > 0 ? 0 : ids.count - 1)]
            return true
        case .open:
            guard store.activeTab == .work, !customizing, layout.layout.isVisible(.agents),
                  let selection, stepIDs.contains(selection), let row = sections.visibleRow(for: selection),
                  row.isActionable else { return false }
            store.open(row.session)
            return true
        }
    }
}

/// Who waits, then who works. Everything else is one level down.
private struct DashboardHeadline: View {
    @Environment(\.locale) private var locale
    let sections: SessionSections
    let empty: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.system(size: 16, weight: .semibold, design: .rounded))
                .foregroundStyle(sections.waiting.isEmpty ? Color.primary : .attention)
            Text(details).font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
        }.lineLimit(1).accessibilityElement(children: .combine)
    }

    private var title: LocalizedStringKey {
        if empty { return "No agents yet" }
        if !sections.waiting.isEmpty { return sections.waiting.count == 1 ? "1 needs you" : "\(sections.waiting.count) need you" }
        return sections.working.isEmpty ? "Nothing needs you" : "\(sections.working.count) working"
    }

    private var details: String {
        let ui = locale.interfaceLanguage
        if empty { return ui.string("Watching local agent history") }
        var parts: [String] = []
        if sections.waiting.isEmpty { parts.append(ui.string(sections.working.isEmpty ? "No agents working" : "Nothing needs you")) }
        else { parts.append(sections.working.isEmpty ? ui.string("No others working") : ui.format("%lld working", sections.working.count)) }
        if !sections.check.isEmpty { parts.append(ui.format("%lld to check", sections.check.count)) }
        let new = sections.newResults.count
        if new > 0 { parts.append(new == 1 ? ui.string("1 new result") : ui.format("%lld new results", new)) }
        return parts.joined(separator: " · ")
    }
}

/// Everything that used to be an unlabelled icon.
private struct PanelMenu: View {
    @ObservedObject var store: MonitorStore
    @ObservedObject var layout: DashboardLayoutStore
    let selected: CodexSession?
    let customize: () -> Void
    @Environment(\.openWindow) private var openWindow

    private var version: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        return "VibeMonitoring " + (build.map { "\(version) (\($0))" } ?? version)
    }

    var body: some View {
        Menu {
            Button("Dev Center…") { show("development") }
            Button("Refresh") { Task { await store.refresh(relist: true); await store.quickping.refresh() } }
            Button(store.load.findings.isEmpty ? "Diagnose agents…" : "Diagnose agents… · \(store.load.findings.count) to review") {
                store.diagnostics.select(store.focusedSession.flatMap { focus in store.snapshot.sessions.first { $0.identity == focus.identity } } ?? selected)
                show("agent-diagnostics")
            }
            Divider()
            Button("Customize panel…", action: customize)
            Button("Show guide") { layout.showGuide() }
            Button("Settings…") { show("preferences") }
            Divider()
            Text(version)
            Text(LocalizedStringKey(store.control.isActive ? "Agent replies are on" : "Agents are read only"))
            Divider()
            if layout.layout.vpnAvailable {
                Button("Quit · keep current network mode") { NSApp.terminate(nil) }
                Button("Quit and allow direct Internet…") {
                    VPNActionConfirmation.perform("Quit and allow direct Internet", direct: true, activeTurns: store.activeCount) {
                        store.vpn.allowDirect(quit: true)
                    }
                }.disabled(store.vpn.busy || !store.vpn.networkLock.ready)
            } else {
                Button("Quit VibeMonitoring") { NSApp.terminate(nil) }
            }
        } label: {
            Image(systemName: store.load.findings.isEmpty ? "ellipsis.circle" : "ellipsis.circle.fill")
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("Refresh, diagnose, settings and quit").accessibilityLabel("More")
    }

    private func show(_ id: String) { NSApp.activate(ignoringOtherApps: true); openWindow(id: id) }
}

/// One strip on every tab except Network: what happened to the connection and one thing to do about it.
private struct NetworkBanner: View {
    @ObservedObject var store: VPNStore
    let activeTurns: Int
    let details: () -> Void

    var body: some View {
        if store.needsAttention {
            HStack(spacing: 9) {
                Image(systemName: "exclamationmark.shield.fill").foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 1) {
                    Text(LocalizedStringKey(title)).fontWeight(.semibold)
                    if let consequence { Text(consequence).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 4)
                if case .suggest(let node, _) = store.failover {
                    Button("Switch server") { store.confirmFailover(to: node, activeTurns: activeTurns) }.help("Switch to \(store.nodeName(node))")
                }
                Button("Details", action: details)
            }
            .font(.system(size: 11)).controlSize(.small)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(.red.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal, 20).padding(.bottom, 10)
            .accessibilityElement(children: .contain)
        }
    }

    private var title: String {
        switch store.failover {
        case .suggest: return "VPN server is not responding"
        case .warn: return "Network is unstable"
        default: return store.statusTitle
        }
    }

    /// Only what the lock confirms: an unconfirmed lock does not mean the Internet is blocked, or open.
    private var consequence: String? {
        if store.networkLock.disabledOutsideApp { return nil }
        if store.networkLock.confirmed, store.networkLock.locked || store.state == .blocked { return "Internet is blocked" }
        return store.state == .unverified ? "Protection is not confirmed" : nil
    }
}

private struct PanelTabs: View {
    @ObservedObject var store: MonitorStore
    @ObservedObject var layout: DashboardLayoutStore

    var body: some View {
        let tabs = store.visibleTabs
        HStack(spacing: 0) {
            ForEach(Array(tabs.enumerated()), id: \.element) { index, tab in
                Button { store.tab = tab } label: {
                    HStack(spacing: 5) {
                        Image(systemName: tab.icon)
                        Text(LocalizedStringKey(tab.title)).fontWeight(store.activeTab == tab ? .semibold : .regular)
                        TabDot(store: store, vpn: store.vpn, quickping: store.quickping, tab: tab)
                    }
                    .font(.system(size: 12)).foregroundStyle(store.activeTab == tab ? Color.indigo : .secondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 8)
                    .background(store.activeTab == tab ? Color.indigo.opacity(0.11) : Color.clear, in: RoundedRectangle(cornerRadius: 9))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("⌘\(index + 1)")
                .accessibilityAddTraits(store.activeTab == tab ? .isSelected : [])
            }
        }
        .padding(6)
        .background(.secondary.opacity(0.05))
        .overlay(alignment: .top) { Divider() }
    }
}

/// A problem on a tab that is not open.
struct TabDot: View {
    @ObservedObject var store: MonitorStore
    @ObservedObject var vpn: VPNStore
    @ObservedObject var quickping: QuickpingStore
    let tab: DashboardTab

    var body: some View {
        if let problem { Circle().fill(Color.attention).frame(width: 6, height: 6).help(problem).accessibilityLabel(problem) }
    }

    private var problem: String? {
        switch tab {
        case .work: return nil
        case .usage: return store.limitsProblem ? "A limit is close or could not be read" : nil
        case .mac:
            if store.load.report?.snapshot.pressure == .critical { return "Memory pressure is critical" }
            return store.load.findings.isEmpty ? nil : "Processes to review"
        case .network:
            if vpn.needsAttention { return vpn.statusTitle }
            return !quickping.stale && quickping.snapshot?.services.contains { $0.status == "down" } == true ? "A service is down" : nil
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
                    .font(.callout).foregroundStyle(Color.attention).padding(12).cardBackground()
            }
        }
    }
}

/// The task, then who works on it and what it needs. Everything else opens on click.
struct SessionRow: View {
    @Environment(\.locale) private var locale
    enum Place { case project, lane }

    @Environment(\.openWindow) private var openWindow
    let row: SessionSections.Row
    let load: LoadGroup?
    @ObservedObject var store: MonitorStore
    @ObservedObject var layout: DashboardLayoutStore
    @ObservedObject var control: AgentControlStore

    var inspector = false
    var place = Place.lane
    var projectTitle: String?
    /// Result of the checks for the commit this checkout is on; nil when unknown or not asked for.
    var ci: GitHubReport.Checks?
    var selected = false
    @State private var inspectorOpen = true
    private var session: CodexSession { row.session }
    private var expanded: Bool { inspector ? inspectorOpen : layout.openSessions.contains(row.id) }
    private var target: AgentControlStore.Target? { control.target(for: session, load: store.load.report) }

    private func open() { store.open(session) }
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
                    if inspector { inspectorOpen.toggle(); return }
                    layout.openSessions.formSymmetricDifference([row.id])
                    if row.isNew { store.markSeen([session]) }
                } label: { headline.contentShape(Rectangle()) }
                    .buttonStyle(.plain).accessibilityLabel(spoken)
                    .accessibilityHint(expanded ? "Hides session details" : "Shows session details")
                if row.phase == .attention, let target {
                    Button("Open", action: open).controlSize(.small).help(target.title)
                }
                Menu { actions } label: { Image(systemName: "ellipsis").foregroundStyle(.secondary) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().foregroundStyle(.secondary)
                    .help("Open, pin or hide").accessibilityLabel("Actions for \(title)")
            }
            if row.mayNeedPermission, !control.claudeConnected, expanded {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("A tool call has no result and its process is idle. Claude Code does not record permission prompts, so this is a guess.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("Show exact requests…") { SettingsTab.agents.open(openWindow) }.buttonStyle(.borderless).fixedSize()
                }.font(.system(size: 10)).padding(.leading, 26)
            }
            if expanded { details.padding(.leading, place == .lane ? 0 : 26) }
            if let note = control.notes[row.id] {
                Text(note).font(.system(size: 10)).foregroundStyle(.secondary).padding(.leading, 26)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }
        .font(.caption).padding(.vertical, 6).padding(.horizontal, 6)
        .background(selected ? Color.indigo.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 7))
        .padding(.horizontal, -6)
        .contextMenu { actions }
        .preference(key: PanelRows.self, value: !inspector && row.isActionable ? [row.id] : [])
        .id(row.id)
    }

    private var passed: Bool { row.phase == .completed && ci == .success }

    private var headline: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: passed ? "checkmark.circle.fill" : row.isNew ? "circle.fill" : row.mayNeedPermission ? "questionmark.circle" : row.phase.symbol)
                .font(.system(size: 11))
                .foregroundStyle(passed ? Color.good : row.isNew ? .indigo : row.mayNeedPermission ? .attention : row.phase.color)
                .frame(width: 18).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(title).font(.system(size: 13, weight: .medium)).lineLimit(place == .lane ? 2 : 1).fixedSize(horizontal: false, vertical: true).help(title)
                    if passed && row.isNew { Circle().fill(Color.indigo).frame(width: 6, height: 6).accessibilityHidden(true) }
                    if row.isPinned { Image(systemName: "pin.fill").font(.system(size: 8)).foregroundStyle(.secondary) }
                    Spacer(minLength: 4)
                    if let date = shownDate {
                        Text(Self.age(date)).monospacedDigit()
                            .help((row.phase == .running ? "Turn started " : "") + date.formatted(date: .abbreviated, time: .standard))
                            .font(.system(size: 10)).foregroundStyle(.secondary).fixedSize()
                    }
                }
                let state = Text(status).foregroundColor(row.phase == .attention || row.mayNeedPermission ? .attention : .secondary)
                Group {
                    // Lanes are narrow: what it needs gets its own line instead of an ellipsis.
                    if place == .lane { Text(context).lineLimit(1).help(context); state.lineLimit(2).fixedSize(horizontal: false, vertical: true).help(status) } else { Text(context + " · ") + state }
                }.font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            }
        }
    }

    /// How long a running turn takes; for the rest, how long ago something happened.
    private var shownDate: Date? { row.phase == .running && !row.mayNeedPermission ? session.stateChangedAt ?? session.lastActivity : session.statusTimestamp }

    private var agentTitle: String { session.claudeRoute == .team ? "TeamClaude" : session.agent.title }

    private var title: String {
        if let name = store.taskName(of: session) { return name }
        return place == .project ? "\(agentTitle) \(session.shortID)" : (projectTitle ?? session.projectName)
    }

    private var context: String {
        let named = store.taskName(of: session) != nil
        if place == .project { return named ? agentTitle : locale.interfaceLanguage.string("No task name") }
        return named ? "\(projectTitle ?? session.projectName) · \(agentTitle)" : agentTitle
    }

    private var status: String {
        let ui = locale.interfaceLanguage
        switch row.phase {
        case .attention: return ui.string(row.reason?.title ?? row.phase.title)
        case _ where row.mayNeedPermission: return ui.string("Quiet, may need permission")
        case .completed:
            switch ci {
            case .success: return ui.string("Finished, CI passed")
            case .failure, .error: return ui.string("Finished, CI failed")
            default: return ui.string("Finished, not checked")
            }
        case .running:
            var parts = [ui.string("Working")]
            if session.activeSubagentCount > 0 {
                parts.append(session.activeSubagentCount == 1 ? ui.string("1 subagent") : ui.format("%lld subagents", session.activeSubagentCount))
            }
            if let load, load.cpu >= 10 {
                parts.append(ui.format("%@ of this Mac", load.macCPUText(cores: store.load.report?.snapshot.cores ?? 0)))
                if let name = load.busiest.first { parts.append(name) }
            }
            return parts.joined(separator: " · ")
        default: return ui.string(row.phase.title)
        }
    }

    private var spoken: String {
        var parts = [title, context, status]
        if row.isNew { parts.append("new") }
        if row.isPinned { parts.append("pinned") }
        if let date = shownDate {
            parts.append(Duration.seconds(max(0, Date().timeIntervalSince(date)).rounded()).formatted(.units(allowed: [.days, .hours, .minutes], width: .wide, maximumUnitCount: 1)))
        }
        return parts.joined(separator: ", ")
    }

    @ViewBuilder private var details: some View {
        VStack(alignment: .leading, spacing: 5) {
            LabeledContent("Status", value: status + (busyWithoutSignal ? ", no journal writes" : ""))
            LabeledContent("Source", value: session.claudeRoute == .team ? "TeamClaude · T3 Code" : session.origin ?? session.agent.title)
            LabeledContent("Model", value: session.model ?? "Not in recent events")
            LabeledContent("Session", value: session.shortID)
            Button("Diagnose session…", action: diagnose).buttonStyle(.plain).foregroundStyle(.tint)
            if let duration = session.turnDuration {
                LabeledContent("Turn duration", value: Duration.seconds(duration).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated)))
            }
            if let load {
                let macCPU = load.macCPUText(cores: store.load.report?.snapshot.cores ?? 0)
                LabeledContent("Load", value: ([AppLanguage.current.format("%@ of this Mac", macCPU), load.memoryText] + load.busiest).joined(separator: " · "))
                    .help(load.isApproximate
                          ? "Estimated attribution: multiple sessions or agents share this project. This load does not change the session status."
                          : "Agent process and everything it started, averaged over about 10 seconds: \(load.cpuText) of one core.")
            }
            if let usage = session.usage {
                LabeledContent("Tokens", value: "in \(compact(usage.input)) · cache \(compact(usage.cachedInput)) · out \(compact(usage.output))")
                    .help("\(session.usageCaption): \(usage.total.formatted()) tokens. Cached input is part of input; reasoning is part of output. These counters are not a bill.")
            }
            if session.agent == .codex || session.agent == .claude, session.usage != nil,
               session.modelBreakdown.keys.contains(where: { $0 != "Unattributed" }) || canReadModels {
                ModelUsageView(summary: UsageSummary([session]), title: "By model")
                if canReadModels {
                    Button(LocalizedStringKey(store.loadingModels == session.id ? "Reading journal…" : "Read full model breakdown")) {
                        store.loadEarlierModels([session.id])
                    }.buttonStyle(.plain).foregroundStyle(.tint).disabled(store.loadingModels != nil)
                        .help("Read earlier token records in this thread once. Large journals may take a while.")
                    if store.modelReadErrors.contains(session.id) { Text("Journal changed or unavailable. Try again.").foregroundStyle(Color.attention) }
                } else if session.modelBreakdown["Unattributed"] != nil {
                    Text("Some token records have no model.").foregroundStyle(.secondary)
                }
            } else if session.agent == .cursor {
                Text("No model or token counts in the local transcript.").foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 7) {
                Button(store.workspace.home.reviews.contains(row.id) ? "Remove reminder" : "Review later") {
                    store.workspace.toggleReview(row.id)
                }
                if let target { Button(target.title, action: open).disabled(control.busy.contains(row.id)) }
                if let path = session.projectPath {
                    Button("Open project folder") { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
                        .disabled(!FileManager.default.fileExists(atPath: path))
                }
            }.buttonStyle(.plain).foregroundStyle(.tint)
            if control.codexMessages, session.agent == .codex { message }
        }.font(.system(size: 11))
    }

    private var canReadModels: Bool {
        session.agent == .codex && session.isPartialHistory && !store.isDemo && !session.readFullBreakdown
            && session.modelBreakdown["Unattributed"] != nil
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
        if row.isNew { Button("Mark as seen") { store.markSeen([session]) } }
        Divider()
        if let project = session.projectKey { toggles("project", project) }
        toggles("session", session.sessionKey)
    }

    @ViewBuilder private func toggles(_ name: String, _ key: String) -> some View {
        let pinned = layout.layout.pinned.contains(key)
        Button(pinned ? "Unpin \(name)" : "Pin \(name)") { layout.layout.setPinned(key, !pinned) }
        Button("Hide \(name)") { layout.layout.setMuted(key, true) }
    }

    static func age(_ date: Date) -> String {
        let seconds = max(0, Int(Date().timeIntervalSince(date)))
        let ui = AppLanguage.current
        switch seconds {
        case ..<60: return ui.format("%llds", seconds)
        case ..<3_600: return ui.format("%lldm", seconds / 60)
        case ..<86_400: return ui.format("%lldh", seconds / 3_600)
        default: return ui.format("%lldd", seconds / 86_400)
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

    /// The README image.
    static func write(to path: String) throws { try writeProjects(to: path) }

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
