import Foundation

/// Local project hints for display only. Never use these paths as working
/// directories for agent commands, Git discovery or worktree maintenance.
struct ProjectMetadata: Sendable {
    var t3: [String: String] = [:]
    var cursor: [String: String] = [:]

    fileprivate static func validPath(_ path: String) -> Bool {
        path.hasPrefix("/") && path.count > 1 && !path.contains("//") &&
            !path.split(separator: "/").contains { $0 == "." || $0 == ".." } &&
            path.rangeOfCharacter(from: .controlCharacters) == nil
    }

    static func t3Projects(worktrees: URL) -> [String: String] {
        let file = worktrees.deletingLastPathComponent().appendingPathComponent("userdata/statev2.sqlite")
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        let query = """
            SELECT json_extract(t.payload_json, '$.worktreePath'), p.workspace_root
            FROM orchestration_v2_projection_threads t
            JOIN projection_projects p ON p.project_id = t.project_id
            WHERE json_valid(t.payload_json)
            LIMIT ?
            """
        // Include archived threads. A partial index could hide conflicting roots.
        guard let rows = try? SQLiteSnapshot.rows(file, query: query, limit: 5001, map: {
            ($0.text(0), $0.text(1))
        }), rows.count <= 5000 else { return [:] }
        let prefix = worktrees.path + "/"
        var candidates: [String: Set<String>] = [:]
        for (tree, root) in rows {
            guard let tree, let root, tree.hasPrefix(prefix), validPath(tree), validPath(root),
                  tree.dropFirst(prefix.count).split(separator: "/").count == 2,
                  !root.hasPrefix(prefix) else { continue }
            candidates[tree, default: []].insert(root)
        }
        return candidates.compactMapValues { $0.count == 1 ? $0.first : nil }
    }
}

/// Cursor may have recorded the original folder even after it was moved.
/// Read only the small workspace descriptors, once per storage directory revision.
struct CursorWorkspaces {
    private struct Workspace: Decodable { let folder: URL }
    private var cache: (directory: URL, modified: Date, index: [String: String])?

    static func key(_ path: String) -> String {
        String(path.dropFirst()).replacingOccurrences(of: "[^a-zA-Z0-9-]", with: "-", options: .regularExpression)
    }

    mutating func index(in directory: URL) -> [String: String] {
        guard let modified = try? directory.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return [:] }
        if let cache, cache.directory == directory, cache.modified == modified { return cache.index }
        guard let children = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil),
              children.count <= 2000 else { return [:] }
        var candidates: [String: Set<String>] = [:]
        for child in children {
            let file = child.appendingPathComponent("workspace.json")
            guard let info = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  info.isRegularFile == true, let size = info.fileSize, size <= 16384,
                  let data = try? Data(contentsOf: file),
                  let url = try? JSONDecoder().decode(Workspace.self, from: data).folder,
                  url.isFileURL, (url.host ?? "").isEmpty, url.query == nil, url.fragment == nil,
                  ProjectMetadata.validPath(url.path) else { continue }
            candidates[Self.key(url.path), default: []].insert(url.path)
        }
        let index = candidates.compactMapValues { $0.count == 1 ? $0.first : nil }
        cache = (directory, modified, index)
        return index
    }
}
