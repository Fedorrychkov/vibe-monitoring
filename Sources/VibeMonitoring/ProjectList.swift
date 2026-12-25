import SwiftUI
import VibeMonitoringCore

extension SessionProject {
    func count(_ phase: SessionPhase) -> Int { checkouts.reduce(0) { $0 + $1.rows.filter { $0.phase == phase && !$0.isCheck }.count } }
    var checkCount: Int { checkouts.reduce(0) { $0 + $1.rows.filter(\.isCheck).count } }
    var newCount: Int { checkouts.reduce(0) { $0 + $1.rows.filter(\.isNew).count } }
}

extension MonitorStore {
    func projects(_ sections: SessionSections) -> [SessionProject] {
        sections.projects(in: worktrees.enabled && worktrees.hasScanned ? worktrees.snapshot : nil, folders: workspace.home.folders)
    }

    /// Only a fresh result for exactly the commit on disk, with nothing changed on top of it.
    func checks(_ project: SessionProject, _ checkout: SessionProject.Checkout) -> GitHubReport.Checks? {
        guard let repository = project.github, let tree = checkout.worktree, tree.status?.isDirty == false,
              isDemo || github.watching[project.id] == repository,
              let commit = GitHubCommit(repository: repository, sha: tree.entry.head ?? "") else { return nil }
        if isDemo { return GitHubReport.demo(pending: commit.sha.hasPrefix("9")).checks }
        guard let reading = github.readings[commit], reading.issue == nil, let report = reading.report,
              !report.isStale(at: Date()) else { return nil }
        return report.checks
    }
}

struct ProjectList: View {
    let projects: [SessionProject]
    @ObservedObject var store: MonitorStore
    let compact: Bool
    /// Many agents at once: one running session per checkout, the rest behind a button.
    let crowded: Bool
    let selection: String?

    var body: some View {
        let names = Dictionary(grouping: projects, by: \.title)
        ForEach(projects) { project in
            Divider()
            ProjectSection(project: project, showPath: (names[project.title]?.count ?? 0) > 1, store: store, github: store.github,
                           compact: compact, crowded: crowded, selection: selection)
        }
    }
}

/// Branches of one project with their checks, without sessions: the dashboard shows those in lanes.
struct ProjectBranches: View {
    let project: SessionProject
    @ObservedObject var store: MonitorStore
    @ObservedObject var github: GitHubStore

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            FolderLinks(project: project, workspace: store.workspace)
            GitHubToggle(project: project, store: store, github: github)
            ForEach(project.checkouts) { CheckoutHeader(project: project, checkout: $0, store: store, github: github) }
        }
    }
}

private struct GitHubToggle: View {
    let project: SessionProject
    @ObservedObject var store: MonitorStore
    @ObservedObject var github: GitHubStore

    var body: some View {
        if let repository = project.github {
            Toggle(isOn: Binding(get: { store.isDemo || github.watching[project.id] == repository },
                                 set: { github.watching[project.id] = $0 ? repository : nil })) {
                Text("GitHub PRs & CI · \(repository.slug)").lineLimit(1).truncationMode(.middle)
            }
            .toggleStyle(.checkbox).controlSize(.small).font(.system(size: 10))
            .disabled(store.isDemo).padding(.bottom, 3)
            .help("Read PRs and checks via gh for this app run. Sends the repository and commit IDs to github.com while expanded.")
        }
    }
}

private struct CheckoutHeader: View {
    let project: SessionProject
    let checkout: SessionProject.Checkout
    @ObservedObject var store: MonitorStore
    @ObservedObject var github: GitHubStore
    @State private var showsChanges = false

    var body: some View {
        if let tree = checkout.worktree {
            branch(tree)
            if let repo = project.github, store.isDemo || github.watching[project.id] == repo {
                if let target = GitHubCommit(repository: repo, sha: tree.entry.head ?? "") {
                    GitHubRow(store: github, project: project.id, commit: target, demo: store.isDemo)
                    if tree.status?.isDirty == true {
                        Text("Changes on disk are newer than this commit.").font(.system(size: 10)).foregroundStyle(.secondary).padding(.horizontal, 7)
                    }
                } else {
                    Text("No commit to check").font(.caption2).foregroundStyle(.secondary)
                }
            }
        } else if checkout.isT3History {
            Label("T3 · project history", systemImage: "clock")
                .font(.caption).foregroundStyle(.secondary).padding(.vertical, 3)
                .help("Matched through T3 Code. No live checkout found for these sessions.")
        }
    }

    @ViewBuilder private func branch(_ tree: AgentWorktree) -> some View {
        HStack(spacing: 5) {
            Menu {
                if let head = tree.entry.head { Text("HEAD · " + head.prefix(10)) }
                Button("Reveal in Finder") { store.worktrees.reveal(tree) }
                Button("Open in Terminal") { store.worktrees.openInTerminal(tree) }
                Button("Open in editor") { store.worktrees.openInEditor(tree) }
            } label: { Image(systemName: "arrow.triangle.branch") }
            .menuStyle(.borderlessButton).fixedSize().disabled(store.isDemo).help("Checkout actions")
            Text(tree.branchTitle).lineLimit(1).truncationMode(.middle).layoutPriority(-1).help(tree.branchTitle)
            Spacer(minLength: 4)
            if let status = tree.status {
                if status.isDirty {
                    Button { showsChanges.toggle() } label: {
                        HStack(spacing: 5) {
                            if status.changedFiles > 0 { Text("\(status.changedFiles) changed") }
                            if status.untrackedFiles > 0 { Text("\(status.untrackedFiles) untracked") }
                            Image(systemName: showsChanges ? "chevron.up" : "chevron.down")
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
        if let status = tree.status, status.isDirty, showsChanges {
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

private struct ProjectSection: View {
    let project: SessionProject
    let showPath: Bool
    @ObservedObject var store: MonitorStore
    @ObservedObject var github: GitHubStore
    let compact: Bool
    /// Many agents at once: one running session per checkout, the rest behind a button.
    let crowded: Bool
    let selection: String?
    @State private var allSessions: Set<String> = []
    @State private var expanded: Bool?

    var body: some View {
        let waiting = project.count(.attention), active = project.count(.running)
        let check = project.checkCount, new = project.newCount
        let open = expanded ?? !project.isQuiet
        VStack(alignment: .leading, spacing: 4) {
            Button { expanded = !open } label: {
                HStack(spacing: 6) {
                    Image(systemName: open ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary).frame(width: 10)
                    Text(showPath ? project.path ?? project.title : project.title)
                        .font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle).layoutPriority(-1)
                    Spacer(minLength: 2)
                    if waiting > 0 { Text(waiting == 1 ? "1 needs you" : "\(waiting) need you").foregroundStyle(Color.attention) }
                    if check > 0 { Text("\(check) to check").foregroundStyle(Color.attention) }
                    if active > 0 { Text("\(active) working").foregroundStyle(.indigo) }
                    if new > 0 { Text(new == 1 ? "1 new result" : "\(new) new results").foregroundStyle(Color.good) }
                    if project.isQuiet, let date = project.checkouts.flatMap(\.rows).compactMap(\.session.lastActivity).max() {
                        Text(SessionRow.age(date) + " ago").foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: 11)).monospacedDigit().contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(project.path ?? "No local folder recorded")
            if open {
                VStack(alignment: .leading, spacing: 4) {
                    FolderLinks(project: project, workspace: store.workspace)
                    GitHubToggle(project: project, store: store, github: github)
                    ForEach(project.checkouts) { checkout in
                        VStack(alignment: .leading, spacing: 0) {
                            CheckoutHeader(project: project, checkout: checkout, store: store, github: github)
                            sessions(checkout)
                        }
                    }
                }.padding(.leading, 14)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder private func sessions(_ checkout: SessionProject.Checkout) -> some View {
        let preview = compact ? checkout.previewRows(recentLimit: 2, workingLimit: crowded ? 1 : 5) : checkout.rows
        let showAll = allSessions.contains(checkout.id)
        let ci = store.checks(project, checkout)
        ForEach(showAll ? checkout.rows : preview) { row in
            SessionRow(row: row, load: store.load.report?.sessions[row.id], store: store,
                       layout: store.layout, control: store.control, place: .project, ci: ci, selected: selection == row.id)
        }
        if preview.count < checkout.rows.count {
            Button(showAll ? "Show fewer" : "Show \(checkout.rows.count - preview.count) more") {
                allSessions.formSymmetricDifference([checkout.id])
            }
            .buttonStyle(.borderless).font(.caption).padding(.vertical, 3)
        }
    }
}

extension DemoPreview {
    private static func quiet() -> MonitorStore {
        let store = MonitorStore(demo: true, startPolling: false)
        store.vpn.failover = .none
        store.refreshClaudeLimits()
        return store
    }

    /// The panel as it opens.
    static func writePanelProjects(to path: String) throws {
        try render(DashboardView(store: quiet(), popover: true), size: NSSize(width: 440, height: 650), to: path)
    }

    static func writeProjects(to path: String) throws { try wide(path) { _ in nil } }

    /// One project with its branches and lanes.
    static func writeProjectPage(to path: String) throws {
        try wide(path) { store in store.projects(store.sections).first { $0.title == "orbit-api" }?.id }
    }

    private static func wide(_ path: String, project: (MonitorStore) -> String?) throws {
        let store = quiet()
        try render(DashboardView(store: store, project: project(store)), size: NSSize(width: 980, height: 640), to: path)
    }

    static func writeEmpty(to path: String) throws {
        let store = quiet()
        store.snapshot.sessions = []
        try render(DashboardView(store: store, popover: true), size: NSSize(width: 440, height: 650), to: path)
    }

    /// Twelve waiting, twenty working and a failed VPN server.
    static func writeBusy(to path: String) throws {
        let store = MonitorStore(demo: true, startPolling: false)
        store.snapshot.sessions = DemoData.manySessions()
        try render(DashboardView(store: store, popover: true), size: NSSize(width: 440, height: 650), to: path)
    }

    static func writeTab(_ tab: DashboardTab, to path: String) throws {
        let store = MonitorStore(demo: true, startPolling: false)
        store.refreshClaudeLimits()
        store.tab = tab
        try render(DashboardView(store: store, popover: true), size: NSSize(width: 440, height: 650), to: path)
    }

    static func writeSelectedSession(to path: String) throws {
        let store = quiet()
        store.focusedSession = SessionFocus(identity: "codex:demo-finished")
        try render(DashboardView(store: store, popover: true), size: NSSize(width: 440, height: 650), to: path)
    }

    static func writeCosts(to path: String) throws {
        let store = MonitorStore(demo: true, startPolling: false)
        store.period = .week
        store.layout.layout.setOpen(.usageByModel, true)
        try render(UsageByModel(store: store, projects: true).padding(20), size: NSSize(width: 440, height: 420), to: path)
    }
}
