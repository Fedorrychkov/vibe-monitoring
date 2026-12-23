import Foundation

/// A repository may have several checkouts. A folder with no known repository
/// stays separate, even when its name matches a repository elsewhere.
public struct SessionProject: Identifiable, Sendable {
    public struct Checkout: Identifiable, Sendable {
        public let worktree: AgentWorktree?
        public var id: String { worktree?.path ?? "folder" }
        public fileprivate(set) var rows: [SessionSections.Row]
    }

    public let id: String
    public let path: String?
    public let title: String
    public fileprivate(set) var checkouts: [Checkout]
}

public extension SessionSections {
    /// Preserve the dashboard's filters and ordering. The first visible row
    /// determines the priority of its repository and checkout.
    func projects(in snapshot: WorktreeSnapshot?) -> [SessionProject] {
        var locations: [String: (repository: WorktreeRepository, tree: AgentWorktree)] = [:]
        for repository in snapshot?.repositories ?? [] {
            for tree in repository.worktrees where !tree.entry.isBare && !tree.entry.isPrunable {
                // A nested repository may also have been indexed by its parent.
                for folder in tree.sessionFolders.union([tree.path]) {
                    if let existing = locations[folder], existing.tree.path.count >= tree.path.count { continue }
                    locations[folder] = (repository, tree)
                }
            }
        }

        var projects: [SessionProject] = []
        var indices: [String: Int] = [:]
        for row in waiting + working + recent {
            let folder = row.session.projectPath.flatMap { $0.hasPrefix("/") ? $0 : nil }
            let match = folder.flatMap { locations[$0] }
            let path = match?.repository.mainPath ?? folder
            let key = match.map { "git:" + $0.repository.id } ?? folder.map { "folder:" + $0 } ?? "unknown"
            let index = indices[key] ?? projects.count
            if index == projects.count {
                indices[key] = index
                let title = path.map { ($0 as NSString).lastPathComponent } ?? "Unknown project"
                projects.append(SessionProject(id: key, path: path, title: title, checkouts: []))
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
