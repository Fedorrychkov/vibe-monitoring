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
