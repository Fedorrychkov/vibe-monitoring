import AppKit
import SwiftUI
import VibeMonitoringCore

/// Projects with what each one needs: waiting, uncertain, working and new results. Quiet projects stay folded.
struct WorkBlock: View {
    @ObservedObject var store: MonitorStore
    @ObservedObject var layout: DashboardLayoutStore
    let sections: SessionSections
    let compact: Bool
    let selection: String?
    let customize: () -> Void
    @State private var allProjects = false

    private static let quietProjects = 6

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            WorkBar(store: store, sections: sections, results: sections.newResults, customize: customize)
            if (store.snapshot.sessions.isEmpty && store.workspace.home.folders.isEmpty) {
                NoAgents(store: store)
            } else {
                let projects = store.projects(sections)
                let quiet = projects.filter(\.isQuiet)
                let shown = allProjects ? projects : projects.filter { project in !project.isQuiet || quiet.prefix(Self.quietProjects).contains { $0.id == project.id } }
                if projects.isEmpty {
                    Text("Nothing else to show.").font(.caption).foregroundStyle(.secondary).padding(.vertical, 8)
                }
                ProjectList(projects: shown, store: store, compact: compact, crowded: sections.working.count > 8, selection: selection)
                if quiet.count > Self.quietProjects {
                    Button(allProjects ? LocalizedStringKey("Show fewer") : LocalizedStringKey("Show \(quiet.count - Self.quietProjects) more projects")) { allProjects.toggle() }
                        .buttonStyle(.borderless).font(.caption)
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground()
    }
}

/// Filter, unseen results and hidden sessions, shared by the panel and the wide dashboard.
struct WorkBar: View {
    @ObservedObject var store: MonitorStore
    let sections: SessionSections
    let results: [SessionSections.Row]
    let customize: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if let agent = store.agentFilter {
                Button { store.agentFilter = nil } label: { Label("Only \(agent.title)", systemImage: "xmark.circle.fill") }
                    .help("Show all agents")
            }
            let new = results
            if !new.isEmpty {
                Button("Mark \(new.count) as seen") { store.markSeen(new.map(\.session)) }
                    .help("They stay in the list. A session is new again when its agent finishes another turn.")
            }
            Spacer(minLength: 0)
            if sections.mutedCount > 0 {
                Button("\(sections.mutedCount) hidden" + (sections.mutedActive > 0 ? " · \(sections.mutedActive) active" : ""), action: customize)
                    .foregroundStyle(sections.mutedActive > 0 ? .primary : .secondary).help("Manage hidden projects and sessions")
            }
            Menu {
                Picker("Agent", selection: $store.agentFilter) {
                    Text("All agents").tag(AgentKind?.none)
                    ForEach(AgentKind.allCases.filter { store.enabledAgents.contains($0) }) { agent in
                        Text(agent.title).tag(AgentKind?.some(agent))
                    }
                }.pickerStyle(.inline)
                Toggle("Show finished", isOn: $store.showFinished)
                Toggle("Show task names", isOn: $store.showTaskNames)
            } label: {
                Label("Filter", systemImage: store.agentFilter == nil && store.showFinished
                      ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
            }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().foregroundStyle(.secondary)
        }
        .buttonStyle(.borderless).font(.caption)
    }
}

/// The first useful step on a Mac where no agent has run yet.
private struct NoAgents: View {
    @ObservedObject var store: MonitorStore
    @Environment(\.openWindow) private var openWindow
    private let command = "claude \"explain this project\""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if store.enabledAgents.isEmpty {
                Text("All agents are turned off").font(.system(size: 14, weight: .semibold))
                Button("Choose agents…") { SettingsTab.agents.open(openWindow) }
            } else {
                Text("Start any agent, it appears here").font(.system(size: 14, weight: .semibold))
                Text("VibeMonitoring reads the history your agents already keep on this Mac. There is no account and nothing to connect. For example, run this in a project folder:")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text(command).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                HStack {
                    Button("Copy command") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(command, forType: .string)
                    }
                    Button("Choose agents…") { SettingsTab.agents.open(openWindow) }
                }
            }
        }.font(.caption).padding(.vertical, 16)
    }
}

/// The large window: projects on the left, and whose turn it is on the right.
struct WideDashboard<Cards: View, Blocks: View>: View {
    @ObservedObject var store: MonitorStore
    @ObservedObject var layout: DashboardLayoutStore
    @ObservedObject var github: GitHubStore
    let catalog: SessionSections
    let sections: SessionSections
    let scope: WorkScope?
    @Binding var project: String?
    let selection: String?
    @ViewBuilder let cards: () -> Cards
    @ViewBuilder let block: (DashboardTab) -> Blocks

    var body: some View {
        let projects = layout.layout.isVisible(.agents) ? store.projects(catalog) : []
        let current = projects.first { $0.id == project }
        HStack(spacing: 0) {
            sidebar(projects)
            Divider()
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if store.activeTab == .work {
                            cards()
                            if (store.snapshot.sessions.isEmpty && store.workspace.home.folders.isEmpty) || !layout.layout.isVisible(.agents) {
                                block(.work)
                            } else if project != nil && current == nil {
                                Text("No sessions for this project match the current filters.").foregroundStyle(.secondary)
                                Button("All projects") { project = nil }
                            } else {
                                work(current, projects: projects)
                                if current == nil, layout.layout.isVisible(.worktrees) { WorktreeSummaryCard(store: store.worktrees) }
                            }
                        } else {
                            block(store.activeTab)
                        }
                    }
                    .padding(16).frame(maxWidth: store.activeTab == .work ? .infinity : 640, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .onChange(of: layout.guide?.id) { id in
                    if let id { DispatchQueue.main.async { reader.scrollTo(id, anchor: .top) } }
                }
                .onChange(of: store.focusedSession?.id) { id in
                    if let id { DispatchQueue.main.async { reader.scrollTo(id, anchor: .top) } }
                }
                .onChange(of: selection) { if let id = $0 { reader.scrollTo(id) } }
            }
        }
    }

    private func sidebar(_ projects: [SessionProject]) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 1) {
                item("All projects", icon: "square.grid.2x2", on: store.activeTab == .work && project == nil, waiting: catalog.waiting.count) { store.tab = .work; project = nil }
                Text("Projects").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary).padding(.horizontal, 8).padding(.top, 10).padding(.bottom, 2)
                ForEach(projects) { value in
                    item(value.title, on: store.activeTab == .work && project == value.id, waiting: value.count(.attention), working: value.count(.running)) {
                        store.tab = .work
                        project = value.id
                    }.help(value.path ?? "No local folder recorded")
                }
                Text("This Mac").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary).padding(.horizontal, 8).padding(.top, 10).padding(.bottom, 2)
                ForEach(store.visibleTabs.filter { $0 != .work }) { tab in
                    item(tab.title, icon: tab.icon, on: store.activeTab == tab, dot: tab) { store.tab = tab }
                }
            }.padding(8)
        }
        .frame(width: 192).background(.secondary.opacity(0.05))
    }

    private func item(_ title: String, icon: String = "folder", on: Bool, waiting: Int = 0, working: Int = 0, dot: DashboardTab? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon).frame(width: 14).foregroundStyle(on ? Color.indigo : .secondary)
                (icon == "folder" ? Text(verbatim: title) : Text(LocalizedStringKey(title))).fontWeight(on ? .semibold : .regular).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 2)
                if let dot { TabDot(store: store, vpn: store.vpn, quickping: store.quickping, tab: dot) }
                if waiting > 0 { Text("\(waiting)").fontWeight(.semibold).foregroundStyle(Color.attention).accessibilityLabel("\(waiting) need you") }
                else if working > 0 { Text("\(working)").foregroundStyle(.secondary).accessibilityLabel("\(working) working") }
            }
            .font(.system(size: 12)).padding(.horizontal, 8).padding(.vertical, 8).contentShape(Rectangle())
            .background(on ? Color.indigo.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }

    private struct RowContext {
        let title: String
        let checks: GitHubReport.Checks?
    }

    /// Keep the resolved repository name and exact checkout even in All projects.
    private func rowContexts(_ projects: [SessionProject]) -> [String: RowContext] {
        var result: [String: RowContext] = [:]
        for project in projects {
            for checkout in project.checkouts {
                let info = RowContext(title: project.title, checks: store.checks(project, checkout))
                for row in checkout.rows { result[row.id] = info }
            }
        }
        return result
    }

    @ViewBuilder private func work(_ current: SessionProject?, projects: [SessionProject]) -> some View {
        let context = rowContexts(current.map { [$0] } ?? projects)
        let visible = Set(sections.all.map(\.id))
        let rows = current?.rows.filter { visible.contains($0.id) } ?? sections.all
        WorkBar(store: store, sections: sections, results: rows.filter(\.isNew)) { SettingsTab.panel.open(openWindow) }
        if let current {
            HStack {
                Text(current.title).font(.system(size: 18, weight: .semibold)).lineLimit(1)
                Spacer()
                if let path = current.path, store.isDemo || FileManager.default.fileExists(atPath: path + "/.git") { NewTaskButton(store: store, folder: path).controlSize(.small) }
            }
            ProjectBranches(project: current, store: store, github: github)
        }
        let review = rows.filter { !($0.phase == .attention || $0.isCheck || $0.phase == .running) }
        HStack(alignment: .top, spacing: 12) {
            if scope == nil || scope == .waiting {
                lane("Your turn", rows.filter { $0.phase == .attention || $0.isCheck }, color: .attention, empty: "Nothing needs you", context: context)
            }
            if scope == nil || scope == .working {
                lane("In progress", rows.filter { $0.phase == .running && !$0.isCheck }, color: .indigo, empty: "No agents working", context: context)
            }
            if scope == nil || scope == .results {
                lane(scope == .results ? "New results" : "To review", review, color: .good, empty: scope == .results ? "No unread results" : "No results yet", context: context)
            }
        }
    }

    @Environment(\.openWindow) private var openWindow
    @State private var longLanes: Set<String> = []

    private func lane(_ title: String, _ rows: [SessionSections.Row], color: Color, empty: String, context: [String: RowContext]) -> some View {
        let limit = 12
        let all = longLanes.contains(title)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(LocalizedStringKey(title)).font(.system(size: 13, weight: .semibold))
                Spacer()
                Text("\(rows.count)").font(.caption.weight(.semibold)).foregroundStyle(color).monospacedDigit()
                    .padding(.horizontal, 7).padding(.vertical, 3).background(color.opacity(0.1), in: Capsule())
            }
            if rows.isEmpty { Text(LocalizedStringKey(empty)).font(.caption).foregroundStyle(.secondary).padding(.vertical, 8) }
            ForEach(all ? rows : Array(rows.prefix(limit))) { row in
                Divider().padding(.vertical, 3)
                SessionRow(row: row, load: store.load.report?.sessions[row.id], store: store, layout: layout, control: store.control,
                           place: .lane, projectTitle: context[row.id]?.title, ci: context[row.id]?.checks,
                           selected: selection == row.id)
            }
            if rows.count > limit {
                Button(all ? LocalizedStringKey("Show fewer") : LocalizedStringKey("Show \(rows.count - limit) more")) { longLanes.formSymmetricDifference([title]) }
                    .buttonStyle(.borderless).font(.caption)
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .topLeading).cardBackground()
    }
}
