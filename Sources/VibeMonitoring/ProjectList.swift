import SwiftUI
import VibeMonitoringCore

struct ProjectList: View {
    @ObservedObject var store: MonitorStore
    @ObservedObject var worktrees: WorktreeStore
    let sections: SessionSections
    let compact: Bool

    var body: some View {
        let snapshot = worktrees.enabled && worktrees.hasScanned ? worktrees.snapshot : nil
        let projects = sections.projects(in: snapshot)
        if !projects.isEmpty {
            HStack(spacing: 5) {
                if let snapshot {
                    Text("Local Git · \(snapshot.updatedAt.formatted(date: .omitted, time: .shortened))")
                    if let issue = snapshot.issue { Text(issue).foregroundStyle(.orange) }
                } else {
                    Text(worktrees.enabled ? "Matching folders to worktrees…" : "Grouped by folder · Worktrees off")
                }
                Spacer()
                if worktrees.isScanning { ProgressView().controlSize(.mini) }
            }
            .font(.system(size: 10)).foregroundStyle(.secondary)
            .help("Changes belong to the whole checkout. Git status cannot tell which agent or person made them.")
            let names = Dictionary(grouping: projects, by: \.title)
            ForEach(projects) { project in
                Divider()
                ProjectSection(project: project, showPath: (names[project.title]?.count ?? 0) > 1, store: store, github: store.github, compact: compact)
            }
        }
    }
}

private struct ProjectSection: View {
    let project: SessionProject
    let showPath: Bool
    @ObservedObject var store: MonitorStore
    @ObservedObject var github: GitHubStore
    let compact: Bool
    @State private var allSessions: Set<String> = []
    @State private var expanded: Bool?
    @State private var openChanges: Set<String> = []

    var body: some View {
        let rows = project.checkouts.flatMap(\.rows)
        let waiting = rows.filter { $0.phase == .attention }.count
        let active = rows.filter { $0.phase == .running }.count
        let open = expanded ?? (waiting + active > 0 || rows.contains(where: \.isPinned))
        VStack(alignment: .leading, spacing: 4) {
            Button { expanded = !open } label: {
                HStack(spacing: 6) {
                    Image(systemName: open ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary).frame(width: 10)
                    Text(showPath ? project.path ?? project.title : project.title)
                        .font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.middle).layoutPriority(-1)
                    Text("\(rows.count)").monospacedDigit().foregroundStyle(.secondary).fixedSize()
                    Spacer(minLength: 2)
                    if waiting > 0 { Text(waiting == 1 ? "1 needs you" : "\(waiting) need you").foregroundStyle(.orange) }
                    if active > 0 { Text("\(active) working").foregroundStyle(.indigo) }
                    if waiting + active == 0 { Text("Recent").foregroundStyle(.secondary) }
                }
                .font(.system(size: 10)).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(project.path ?? "No local folder recorded")
            if open {
                if let repository = project.github {
                    Toggle(isOn: Binding(get: { store.isDemo || github.watching[project.id] == repository },
                                         set: { github.watching[project.id] = $0 ? repository : nil })) {
                        Text("GitHub PRs & CI · \(repository.slug)").lineLimit(1).truncationMode(.middle)
                    }
                    .toggleStyle(.checkbox).controlSize(.small).font(.system(size: 10))
                    .disabled(store.isDemo).padding(.leading, 14).padding(.bottom, 3)
                    .help("Read PRs and checks via gh for this app run. Sends the repository and commit IDs to github.com while expanded.")
                }
                ForEach(project.checkouts) { checkout in
                    VStack(alignment: .leading, spacing: 0) {
                        if let tree = checkout.worktree {
                            branch(tree)
                            if let repo = project.github, store.isDemo || github.watching[project.id] == repo {
                                if let target = GitHubCommit(repository: repo, sha: tree.entry.head ?? "") {
                                    GitHubRow(store: github, project: project.id, commit: target, demo: store.isDemo)
                                } else {
                                    Text("No commit to check").font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                        } else if checkout.isT3History {
                            Label("T3 · project history", systemImage: "clock")
                                .font(.caption).foregroundStyle(.secondary).padding(.vertical, 3)
                                .help("Matched through T3 Code. No live checkout found for these sessions.")
                        }
                        let preview = compact ? checkout.previewRows(recentLimit: 3) : checkout.rows
                        let showAll = allSessions.contains(checkout.id)
                        ForEach(showAll ? checkout.rows : preview) { row in
                            SessionRow(row: row, load: store.load.report?.sessions[row.id], store: store,
                                       layout: store.layout, control: store.control, inProject: true)
                        }
                        if preview.count < checkout.rows.count {
                            Button(showAll ? "Show fewer" : "Show \(checkout.rows.count - preview.count) more sessions") {
                                allSessions.formSymmetricDifference([checkout.id])
                            }
                            .buttonStyle(.borderless).font(.caption).padding(.vertical, 3)
                        }
                    }
                    .padding(.leading, 14)
                }
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder private func branch(_ tree: AgentWorktree) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "arrow.triangle.branch")
            Text(tree.branchTitle).lineLimit(1).truncationMode(.middle).layoutPriority(-1).help(tree.branchTitle)
            Spacer(minLength: 4)
            if let status = tree.status {
                if status.isDirty {
                    Button { openChanges.formSymmetricDifference([tree.id]) } label: {
                        HStack(spacing: 5) {
                            if status.changedFiles > 0 { Text("\(status.changedFiles) changed") }
                            if status.untrackedFiles > 0 { Text("\(status.untrackedFiles) untracked") }
                            Image(systemName: openChanges.contains(tree.id) ? "chevron.up" : "chevron.down")
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).foregroundStyle(.indigo)
                    .help("Show or hide Git changes across this checkout")
                } else { Text("Clean") }
                if status.upstreamGone { Text("Upstream gone") }
                if status.ahead > 0 { Text("↑\(status.ahead)").help("Commits ahead of upstream") }
                if status.behind > 0 { Text("↓\(status.behind)").help("Commits behind upstream") }
            } else { Text("Status unavailable") }
        }
        .font(.system(size: 10)).foregroundStyle(.secondary).monospacedDigit()
        .padding(.horizontal, 7).padding(.vertical, 4)
        .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
        .help(tree.path)
        if let status = tree.status, status.isDirty, openChanges.contains(tree.id) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Checkout changes · all contributors").foregroundStyle(.secondary)
                Text(verbatim: status.changes.joined(separator: "\n"))
                    .font(.system(size: 10, design: .monospaced)).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                let more = status.changedFiles + status.untrackedFiles - status.changes.count
                if more > 0 { Text("\(more) more entries in Git").foregroundStyle(.secondary) }
            }
            .font(.system(size: 10))
            .padding(7).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

extension DemoPreview {
    static func writeProjects(to path: String) throws { try renderProjects(path, popover: false) }
    static func writePanelProjects(to path: String) throws { try renderProjects(path, popover: true) }

    private static func renderProjects(_ path: String, popover: Bool) throws {
        let store = MonitorStore(demo: true, startPolling: false)
        store.vpn.failover = .none
        store.groupByProject = true
        for block in DashboardBlock.allCases where block != .agents && block != .load {
            store.layout.layout.setVisible(block, false)
        }
        store.layout.layout.setExpanded(.load, true)
        var waiting = CodexSession(id: "81bf5cc0", agent: .claude)
        waiting.projectPath = "/demo/home/.codex/worktrees/invoices/orbit-api"
        waiting.phase = .attention
        waiting.lastActivity = Date().addingTimeInterval(-90)
        waiting.stateChangedAt = waiting.lastActivity
        store.snapshot.sessions.removeAll { $0.phase == .attention || $0.id == "demo-stale" }
        store.snapshot.sessions.append(waiting)
        let size = popover ? NSSize(width: 440, height: 650) : NSSize(width: 520, height: 860)
        try render(DashboardView(store: store, popover: popover), size: size, to: path)
    }

    static func writeCosts(to path: String) throws {
        let store = MonitorStore(demo: true, startPolling: false)
        store.period = .week
        store.layout.layout.setExpanded(.usageByModel, true)
        try render(UsageByModel(store: store, projects: true).padding(20), size: NSSize(width: 440, height: 420), to: path)
    }
}
