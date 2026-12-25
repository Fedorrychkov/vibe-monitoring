import Foundation

/// A repository may have several checkouts. A folder with no known repository
/// stays separate, even when its name matches a repository elsewhere.
public struct SessionProject: Identifiable, Sendable {
    public struct Checkout: Identifiable, Sendable {
        public let worktree: AgentWorktree?
        public let isT3History: Bool
        public var id: String { worktree?.path ?? (isT3History ? "t3-history" : "folder") }
        public fileprivate(set) var rows: [SessionSections.Row]

        /// Waiting, uncertain, new and pinned sessions are always shown. Many running ones and a long history are cut.
        public func previewRows(recentLimit: Int, workingLimit: Int = .max) -> [SessionSections.Row] {
            var remaining = recentLimit, working = workingLimit
            return rows.filter { row in
                if row.isExpanded || row.isPinned || row.isNew || row.isCheck || row.phase == .attention { return true }
                if row.phase == .running { working -= 1; return working >= 0 }
                guard remaining > 0 else { return false }
                remaining -= 1
                return true
            }
        }
    }

    public var rows: [SessionSections.Row] { checkouts.flatMap(\.rows) }
    public var isQuiet: Bool { manualFolders.isEmpty && !checkouts.contains { $0.rows.contains { $0.isPinned || $0.isExpanded || $0.isActionable } } }

    public let id: String
    public let path: String?
    public let title: String
    public fileprivate(set) var manualFolders: [String] = []
    public let github: GitHubRepository?
    public fileprivate(set) var checkouts: [Checkout]
}

public extension SessionSections {
    /// Preserve the dashboard's filters and ordering. The first visible row
    /// determines the priority of its repository and checkout.
    func projects(in snapshot: WorktreeSnapshot?, folders: [String] = []) -> [SessionProject] {
        let locations = ProjectLocations(snapshot)
        var projects: [SessionProject] = []
        var indices: [String: Int] = [:]
        for row in all {
            let folder = row.session.projectPath.flatMap { $0.hasPrefix("/") ? $0 : nil }
                ?? row.session.cursorWorkspaceKey.flatMap { locations.metadata.cursor[$0] }
            let location = folder.map { locations.resolve($0) }
            let path = location?.path
            let key = location?.repository.map { "git:" + $0.id } ?? path.map { "folder:" + $0 } ?? "unknown"
            let tree = location?.tree
            let history = location?.isT3History ?? false
            let index = indices[key] ?? projects.count
            if index == projects.count {
                indices[key] = index
                let title = path.map { ($0 as NSString).lastPathComponent } ?? "Unknown project"
                projects.append(SessionProject(id: key, path: path, title: title, github: location?.repository?.github, checkouts: []))
            }
            if let checkout = projects[index].checkouts.firstIndex(where: { $0.worktree?.path == tree?.path && $0.isT3History == history }) {
                projects[index].checkouts[checkout].rows.append(row)
            } else {
                projects[index].checkouts.append(.init(worktree: tree, isT3History: history, rows: [row]))
            }
        }
        // Keep explicitly selected directories even with no visible sessions.
        for folder in folders where folder.hasPrefix("/") {
            let location = locations.resolve(folder)
            let key = location.repository.map { "git:" + $0.id } ?? "folder:" + location.path
            let index = indices[key] ?? projects.count
            if index == projects.count {
                indices[key] = index
                projects.append(SessionProject(id: key, path: location.path,
                    title: (location.path as NSString).lastPathComponent, github: location.repository?.github, checkouts: []))
            }
            if !projects[index].manualFolders.contains(folder) { projects[index].manualFolders.append(folder) }
            if let tree = location.tree, !projects[index].checkouts.contains(where: { $0.worktree?.path == tree.path }) {
                projects[index].checkouts.append(.init(worktree: tree, isT3History: false, rows: []))
            }
        }
        return projects
    }
}

/// Match recorded paths without accessing the filesystem on the UI thread.
/// Only use aliases for the exact folder recorded by the worktree scanner.
struct ProjectLocations {
    typealias Match = (repository: WorktreeRepository, tree: AgentWorktree)
    private var folders: [String: Match] = [:]
    private var roots: [String: Match] = [:]

    let metadata: ProjectMetadata

    init(_ snapshot: WorktreeSnapshot?) {
        metadata = snapshot?.metadata ?? ProjectMetadata()
        for repository in snapshot?.repositories ?? [] {
            for tree in repository.worktrees where !tree.entry.isBare && !tree.entry.isPrunable {
                roots[tree.path] = (repository, tree)
                for folder in tree.sessionFolders {
                    if let existing = folders[folder], existing.tree.path.count >= tree.path.count { continue }
                    folders[folder] = (repository, tree)
                }
            }
        }
    }

    struct Location {
        let path: String
        let repository: WorktreeRepository?
        let tree: AgentWorktree?
        let isT3History: Bool
    }

    func resolve(_ folder: String) -> Location {
        if let live = match(folder) {
            return Location(path: live.repository.mainPath, repository: live.repository, tree: live.tree, isT3History: false)
        }
        if let root = nearest(folder, in: metadata.t3) {
            let repository = match(root)?.repository
            return Location(path: repository?.mainPath ?? root, repository: repository, tree: nil, isT3History: true)
        }
        return Location(path: folder, repository: nil, tree: nil, isT3History: false)
    }

    private func match(_ folder: String) -> Match? {
        roots[folder] ?? folders[folder] ?? nearest(folder, in: roots)
    }

    private func nearest<T>(_ folder: String, in index: [String: T]) -> T? {
        guard !index.isEmpty, folder.hasPrefix("/"),
              !folder.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }) else { return nil }
        var parent = folder
        while !parent.isEmpty {
            if let value = index[parent] { return value }
            guard let slash = parent.lastIndex(of: "/") else { break }
            parent.removeSubrange(slash...)
        }
        return nil
    }
}

/// Activity filters span all projects. Navigating to a project always opens its history.
public enum WorkSelection: Equatable, Sendable {
    case all, project(String), activity(WorkScope)

    public var project: String? {
        get { if case let .project(id) = self { return id }; return nil }
        set { self = newValue.map(Self.project) ?? .all }
    }

    public var scope: WorkScope? {
        get { if case let .activity(filter) = self { return filter }; return nil }
        set {
            if let newValue { self = .activity(newValue) }
            else if scope != nil { self = .all }
        }
    }

    /// The original sections remain the source of the project sidebar, including
    /// sessions promoted to cards. Only the board omits those duplicate rows.
    public func board(_ sections: SessionSections, promoted: Set<String>) -> SessionSections {
        let visible = sections.excluding(promoted)
        return scope?.apply(to: visible) ?? visible
    }
}

public enum WorkScope: String, CaseIterable, Sendable {
    case waiting = "Your turn", working = "Working", results = "New"
    public func apply(to source: SessionSections) -> SessionSections {
        var copy = source
        if self != .waiting { copy.waiting = []; copy.check = [] }
        if self != .working { copy.working = [] }
        copy.recent = self == .results ? source.newResults : []
        return copy
    }
}
