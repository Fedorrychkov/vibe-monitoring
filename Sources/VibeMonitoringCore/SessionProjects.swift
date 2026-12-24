import Foundation

/// A repository may have several checkouts. A folder with no known repository
/// stays separate, even when its name matches a repository elsewhere.
public struct SessionProject: Identifiable, Sendable {
    public struct Checkout: Identifiable, Sendable {
        public let worktree: AgentWorktree?
        public var id: String { worktree?.path ?? "folder" }
        public fileprivate(set) var rows: [SessionSections.Row]

        /// Keep active and pinned sessions visible even in a checkout with a long history.
        public func previewRows(recentLimit: Int) -> [SessionSections.Row] {
            var remaining = recentLimit
            return rows.filter { row in
                if row.isPinned || row.phase == .running || row.phase == .attention { return true }
                guard remaining > 0 else { return false }
                remaining -= 1
                return true
            }
        }
    }

    public let id: String
    public let path: String?
    public let title: String
    public let github: GitHubRepository?
    public fileprivate(set) var checkouts: [Checkout]
}

public extension SessionSections {
    /// Preserve the dashboard's filters and ordering. The first visible row
    /// determines the priority of its repository and checkout.
    func projects(in snapshot: WorktreeSnapshot?) -> [SessionProject] {
        let locations = ProjectLocations(snapshot)
        var projects: [SessionProject] = []
        var indices: [String: Int] = [:]
        for row in waiting + working + recent {
            let folder = row.session.projectPath.flatMap { $0.hasPrefix("/") ? $0 : nil }
            let match = folder.flatMap { locations.match($0) }
            let path = match?.repository.mainPath ?? folder
            let key = match.map { "git:" + $0.repository.id } ?? folder.map { "folder:" + $0 } ?? "unknown"
            let index = indices[key] ?? projects.count
            if index == projects.count {
                indices[key] = index
                let title = path.map { ($0 as NSString).lastPathComponent } ?? "Unknown project"
                projects.append(SessionProject(id: key, path: path, title: title, github: match?.repository.github, checkouts: []))
            }
            if let checkout = projects[index].checkouts.firstIndex(where: { $0.worktree?.path == match?.tree.path }) {
                projects[index].checkouts[checkout].rows.append(row)
            } else {
                projects[index].checkouts.append(.init(worktree: match?.tree, rows: [row]))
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

    init(_ snapshot: WorktreeSnapshot?) {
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

    func match(_ folder: String) -> Match? {
        if let root = roots[folder] { return root }
        if let exact = folders[folder] { return exact }
        guard !roots.isEmpty, folder.hasPrefix("/"), !folder.split(separator: "/").contains("..") else { return nil }
        var parent = folder
        while let slash = parent.lastIndex(of: "/"), slash != parent.startIndex {
            parent = String(parent[..<slash])
            if let root = roots[parent] { return root }
        }
        return nil
    }
}
