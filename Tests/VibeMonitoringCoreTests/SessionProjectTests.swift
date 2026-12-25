import SQLite3
import XCTest
@testable import VibeMonitoringCore

final class SessionProjectTests: XCTestCase {
    private func session(_ id: String, _ path: String?, _ phase: SessionPhase, agent: AgentKind = .codex) -> CodexSession {
        var value = CodexSession(id: id, agent: agent)
        value.projectPath = path
        value.phase = phase
        return value
    }

    func testMenuPreviewKeepsWaitingWorkingAndPinnedSessionsBeyondRecentLimit() throws {
        var sessions = (1...8).map { session("recent-\($0)", "/repo", .completed) }
        sessions.append(session("working", "/repo", .running))
        sessions.append(session("waiting", "/repo", .attention, agent: .claude))
        let layout = DashboardLayout(pinned: ["session:codex:recent-8"], muted: ["session:codex:recent-1"])
        let sections = SessionSections(sessions: sessions, layout: layout, phase: { $0.phase })
        let checkout = try XCTUnwrap(sections.projects(in: nil).first?.checkouts.first)
        let priority = ["claude:waiting", "codex:working", "codex:recent-8"]
        XCTAssertEqual(checkout.previewRows(recentLimit: 0).map(\.id), priority)
        XCTAssertEqual(checkout.previewRows(recentLimit: 3).map(\.id),
                       priority + ["codex:recent-2", "codex:recent-3", "codex:recent-4"])
        XCTAssertEqual(checkout.rows.count, 9)
        XCTAssertEqual(checkout.previewRows(recentLimit: 20).map(\.id), checkout.rows.map(\.id))
    }

    func testAddedFoldersMergeWithoutInventingAnAgent() {
        let main = "/demo/projects/orbit-api"
        let linked = "/demo/home/.codex/worktrees/invoices/orbit-api"
        let projects = SessionSections(sessions: [session("a", main, .completed)], phase: { $0.phase })
            .projects(in: DemoData.worktrees(), folders: [linked, main, main, "/else/orbit-api"])
        XCTAssertEqual(projects.map(\.manualFolders), [[linked, main], ["/else/orbit-api"]])
        XCTAssertEqual(projects.map { $0.rows.count }, [1, 0])
        XCTAssertEqual(projects.first?.checkouts.count, 2)
        XCTAssertFalse(projects.contains(where: \.isQuiet))
    }

    func testProjectsKeepWorktreesAndSessionStatesSeparate() throws {
        let snapshot = DemoData.worktrees()
        let main = "/demo/projects/orbit-api"
        let linked = "/demo/home/.codex/worktrees/invoices/orbit-api"
        let sessions = [
            session("finished", main, .completed),
            session("busy", "/demo/projects/billing-core", .running),
            session("a", main, .running),
            session("a", linked, .attention, agent: .claude)
        ]
        let projects = SessionSections(sessions: sessions, phase: { $0.phase }).projects(in: snapshot)
        XCTAssertEqual(projects.map(\.title), ["orbit-api", "billing-core"])
        let orbit = try XCTUnwrap(projects.first)
        XCTAssertEqual(orbit.checkouts.map { $0.worktree?.branchTitle }, ["feat/invoices", "main"])
        XCTAssertEqual(orbit.checkouts.map { $0.rows.map(\.id) }, [["claude:a"], ["codex:a", "codex:finished"]])
        XCTAssertEqual(orbit.checkouts.map { $0.worktree?.status?.changedFiles }, [4, 0])
    }

    func testFolderFallbackDoesNotMergeNamesOrInventGitStatus() {
        let sessions = [
            session("a", "/code/app", .running),
            session("b", "/work/app", .running),
            session("c", nil, .running),
            session("d", "", .completed),
            session("e", "/code/app", .completed)
        ]
        let projects = SessionSections(sessions: sessions, phase: { $0.phase }).projects(in: nil)
        XCTAssertEqual(Set(projects.map(\.id)), ["folder:/code/app", "folder:/work/app", "unknown"])
        XCTAssertEqual(projects.first { $0.path == nil }?.checkouts.first?.rows.count, 2)
        XCTAssertEqual(projects.first { $0.path == "/code/app" }?.checkouts.first?.rows.count, 2)
        XCTAssertTrue(projects.allSatisfy { $0.checkouts.count == 1 && $0.checkouts.first?.worktree == nil })
    }

    func testFiltersMutedAndPromotedRowsStayExcluded() {
        let sessions = [
            session("a", "/code", .running), session("a", "/code", .attention, agent: .claude),
            session("b", "/code", .completed), session("c", "/hidden", .running),
            session("selected", "/code", .attention)
        ]
        let sections = SessionSections(sessions: sessions, layout: .init(muted: ["project:/hidden"]),
                                       agent: .codex, showFinished: false, phase: { $0.phase })
        let projects = sections.excluding(["codex:selected"]).projects(in: DemoData.worktrees())
        XCTAssertEqual(projects.flatMap(\.checkouts).flatMap(\.rows).map(\.id), ["codex:a"])
    }

    func testNestedRepositoryWinsRegardlessOfDiscoveryOrder() {
        let path = "/repo/subdir/Sources"
        func repository(_ root: String) -> WorktreeRepository {
            var tree = AgentWorktree(entry: .init(path: root), owner: .main, isMain: true)
            tree.sessionFolders = [path]
            return WorktreeRepository(commonDir: root + "/.git", mainPath: root, worktrees: [tree])
        }
        let parent = repository("/repo")
        let nested = repository("/repo/subdir")
        let sections = SessionSections(sessions: [session("a", path, .running)], phase: { $0.phase })
        for order in [[nested, parent], [parent, nested]] {
            let projects = sections.projects(in: WorktreeSnapshot(repositories: order))
            XCTAssertEqual(projects.map(\.path), ["/repo/subdir"])
            XCTAssertNil(projects.first?.checkouts.first?.worktree?.status)
        }
    }
}

extension SessionProjectTests {
    func testT3HistorySharesProjectWithoutInheritingBranchOrChangingWorkingDirectory() throws {
        let main = "/demo/projects/orbit-api"
        let linked = "/demo/home/.codex/worktrees/invoices/orbit-api"
        let old = "/demo/home/.t3/worktrees/group/t3-old"
        var snapshot = DemoData.worktrees()
        snapshot.metadata.t3 = [old: main, linked: "/wrong"]
        let rows = [session("old", old + "/src", .running), session("main", main, .completed),
                    session("live", linked, .completed)]
        let projects = SessionSections(sessions: rows, phase: { $0.phase }).projects(in: snapshot)
        XCTAssertEqual(projects.map(\.path), [main])
        let checkouts = try XCTUnwrap(projects.first?.checkouts)
        XCTAssertEqual(checkouts.count, 3)
        let history = try XCTUnwrap(checkouts.first(where: \.isT3History))
        XCTAssertNil(history.worktree)
        XCTAssertEqual(history.rows.first?.session.projectPath, old + "/src")
        XCTAssertEqual(Set(checkouts.compactMap { $0.worktree?.path }), [main, linked])
        XCTAssertEqual(ProjectLocations(snapshot).resolve(old + "/../sibling").path, old + "/../sibling")
    }

    func testT3ReadOnlyIndexExcludesConflictsAndUnrelatedFolders() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let db = home.appendingPathComponent(".t3/userdata/statev2.sqlite")
        try FileManager.default.createDirectory(at: db.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let root = home.appendingPathComponent(".t3/worktrees")
        let path = root.path + "/group/t3-old"
        XCTAssertTrue(ProjectMetadata.t3Projects(worktrees: root).isEmpty)
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(db.path, &handle), SQLITE_OK)
        defer { sqlite3_close(handle) }
        let sql = """
            CREATE TABLE projection_projects(project_id TEXT, workspace_root TEXT);
            CREATE TABLE orchestration_v2_projection_threads(project_id TEXT, payload_json TEXT);
            INSERT INTO projection_projects VALUES('a','/projects/main'),('b','/projects/other');
            INSERT INTO orchestration_v2_projection_threads VALUES
              ('a','{"worktreePath":"\(path)"}'),('a','{"worktreePath":"\(path)"}'),
              ('a','{"worktreePath":"\(path)-conflict"}'),('b','{"worktreePath":"\(path)-conflict"}'),
              ('b','{"worktreePath":"/outside/t3-old"}'),('b','{"worktreePath":"\(root.path)/../escape"}'),
              ('b','invalid');
            """
        XCTAssertEqual(sqlite3_exec(handle, sql, nil, nil, nil), SQLITE_OK)
        let snapshot = await WorktreeScanner().scan(sessions: [], roots: [root])
        XCTAssertEqual(snapshot.metadata.t3, [path: "/projects/main"])
        let rows = [session("old", path, .running), session("main", "/projects/main", .completed)]
        let projects = SessionSections(sessions: rows, phase: { $0.phase }).projects(in: snapshot)
        XCTAssertEqual(projects.map(\.title), ["main"])
        XCTAssertEqual(Set(projects.flatMap(\.checkouts).map(\.id)).count, 2)
    }

    func testCursorMetadataGroupsMissingPathButRejectsCollisionsAndRemoteWorkspaces() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let storage = home.appendingPathComponent("Library/Application Support/Cursor/User/workspaceStorage")
        for (i, folder) in ["file:///work/my%20app", "file:///work/a-b", "file:///work/a/b",
                            "file://remote/work/remote", "vscode-remote://host/work/test"].enumerated() {
            let child = storage.appendingPathComponent(String(i))
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: ["folder": folder]).write(to: child.appendingPathComponent("workspace.json"))
        }
        let format = CursorJournalFormat(resolveWorkspace: { _ in nil })
        let cursor = format.makeSession(for: home.appendingPathComponent("c.jsonl"), components: ["work-my-app"])
        let rows = [cursor, session("main", "/work/my app", .completed)]
        let snapshot = await WorktreeScanner().scan(sessions: [cursor], roots: [home.appendingPathComponent(".cursor/worktrees")])
        XCTAssertEqual(snapshot.metadata.cursor, ["work-my-app": "/work/my app"])
        let projects = SessionSections(sessions: rows, phase: { $0.phase }).projects(in: snapshot)
        XCTAssertEqual(projects.map(\.path), ["/work/my app"])
        XCTAssertNil(cursor.projectPath)
    }
}

extension SessionProjectTests {
    func testActivityFilterDoesNotReplaceProjectHistoryWithManualFolders() {
        let catalog = SessionSections(sessions: [
            session("history", "/older", .completed), session("active", "/current", .running)
        ], phase: { $0.phase })
        var work = WorkSelection.activity(.results)
        XCTAssertTrue(work.board(catalog, promoted: []).all.isEmpty)
        let projects = catalog.projects(in: nil, folders: ["/manual"])
        XCTAssertEqual(projects.map(\.path), ["/current", "/older", "/manual"])
        work.project = projects[1].id
        XCTAssertNil(work.scope)
        XCTAssertEqual(work.board(catalog, promoted: ["codex:active"]).all.map(\.id), ["codex:history"])
        work.scope = .working
        XCTAssertNil(work.project)
        XCTAssertEqual(work.board(catalog, promoted: []).all.map(\.id), ["codex:active"])
        work.project = nil
        XCTAssertEqual(work, .all)
        XCTAssertEqual(work.board(catalog, promoted: []).all.count, 2)
    }
}
