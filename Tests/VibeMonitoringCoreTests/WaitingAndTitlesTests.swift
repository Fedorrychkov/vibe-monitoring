import XCTest
@testable import VibeMonitoringCore

final class WaitingAndTitlesTests: XCTestCase {
    private let format = ClaudeJournalFormat()
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func session(_ records: [[String: Any]]) -> CodexSession {
        var value = CodexSession(id: "s", agent: .claude), state = format.initialState()
        let dates = ISO8601DateFormatter()
        for (index, record) in records.enumerated() {
            var line = record
            line["timestamp"] = dates.string(from: start.addingTimeInterval(Double(index)))
            format.apply(try! JSONSerialization.data(withJSONObject: line), to: &value, state: &state)
        }
        return value
    }

    private func prompt(_ mode: String?) -> [String: Any] {
        var value: [String: Any] = ["type": "user", "uuid": "p", "message": ["role": "user", "content": "go"]]
        value["permissionMode"] = mode
        return value
    }

    private func call(_ name: String, id: String = "t1") -> [String: Any] {
        ["type": "assistant", "message": ["id": "m", "stop_reason": "tool_use", "content": [["type": "tool_use", "id": id, "name": name, "input": [:]] as [String: Any]]] as [String: Any]]
    }

    private func result(_ id: String = "t1") -> [String: Any] {
        ["type": "user", "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": id, "content": "ok"]]] as [String: Any]]
    }

    private func load(_ cpu: Double, approximate: Bool = false) -> LoadGroup {
        LoadGroup(id: "x", title: "x", kind: .session("claude:s"), cpu: cpu, memory: 1, processCount: 1, busiest: [], isApproximate: approximate)
    }

    // MARK: May need permission

    func testSilentToolCallInAnAskingModeMayNeedPermission() {
        let value = session([prompt("default"), call("Bash")])
        XCTAssertFalse(value.mayNeedPermission(load: load(0), at: start.addingTimeInterval(30)))
        XCTAssertTrue(value.mayNeedPermission(load: load(0), at: start.addingTimeInterval(60)))
        XCTAssertTrue(value.mayNeedPermission(load: nil, at: start.addingTimeInterval(60)))
        XCTAssertFalse(value.mayNeedPermission(load: load(40), at: start.addingTimeInterval(60)), "a busy build is not a question")
        XCTAssertTrue(value.mayNeedPermission(load: load(40, approximate: true), at: start.addingTimeInterval(60)))
        XCTAssertFalse(value.mayNeedPermission(load: load(0), at: start.addingTimeInterval(4_000)))
    }

    func testModesThatNeverAskAreNotGuessedAbout() {
        for mode in ["bypassPermissions", "dontAsk", "auto", "somethingNew", nil] {
            XCTAssertFalse(session([prompt(mode), call("Bash")]).mayNeedPermission(load: load(0), at: start.addingTimeInterval(90)), mode ?? "nil")
        }
        XCTAssertTrue(session([prompt("acceptEdits"), call("Bash")]).mayNeedPermission(load: load(0), at: start.addingTimeInterval(90)))
    }

    func testAnsweredReadingAndDelegatedCallsAreNotWaiting() {
        let later = start.addingTimeInterval(90)
        XCTAssertFalse(session([prompt("default"), call("Bash"), result()]).mayNeedPermission(load: load(0), at: later))
        for tool in ["Agent", "Read", "TaskOutput"] {
            XCTAssertFalse(session([prompt("default"), call(tool)]).mayNeedPermission(load: load(0), at: later), tool)
        }
        XCTAssertFalse(session([prompt("default"), call("Bash"), prompt("default")]).mayNeedPermission(load: load(0), at: later))
        let parallel = session([prompt("default"), call("Bash", id: "a"), call("Write", id: "b"), result("a")])
        XCTAssertTrue(parallel.mayNeedPermission(load: load(0), at: later), "one of two calls is still open")
        XCTAssertFalse(parallel.mayNeedPermission(load: load(0), at: start.addingTimeInterval(40)))
        var delegated = session([prompt("default"), call("Bash")])
        delegated.foregroundAgents = 1
        XCTAssertFalse(delegated.mayNeedPermission(load: load(0), at: later))
    }

    func testGuessIsACheckNotAWait() {
        let value = session([prompt("default"), call("Bash")]), now = start.addingTimeInterval(60)
        let sections = SessionSections(sessions: [value], now: now, mayNeedPermission: { $0.mayNeedPermission(load: nil, at: now) }) { $0.displayPhase(at: now) }
        XCTAssertTrue(sections.waiting.isEmpty)
        XCTAssertTrue(sections.working.isEmpty)
        XCTAssertEqual(sections.check.first?.mayNeedPermission, true)
        XCTAssertEqual(sections.projects(in: nil).first?.checkouts.first?.previewRows(recentLimit: 0, workingLimit: 0).count, 1)
    }

    // MARK: Reasons

    func testReasonsAreKeptApart() {
        XCTAssertEqual(session([prompt("default"), call("AskUserQuestion")]).attention, .question)
        XCTAssertEqual(session([prompt("default"), call("ExitPlanMode")]).attention, .plan)
        for (stop, reason) in [("max_tokens", AttentionReason.lengthLimit), ("refusal", .refusal)] {
            let value = session([prompt("default"), ["type": "assistant", "message": ["stop_reason": stop, "content": []] as [String: Any]]])
            XCTAssertEqual(value.phase, .attention)
            XCTAssertEqual(value.attention, reason)
        }
        var codex = CodexSession(id: "c")
        let parser = JournalParser()
        for (type, reason) in [("exec_approval_request", AttentionReason.command), ("request_user_input", .question), ("error", .error)] {
            parser.apply(Data(#"{"timestamp":"2026-12-25T10:00:00Z","type":"event_msg","payload":{"type":"\#(type)"}}"#.utf8), to: &codex)
            XCTAssertEqual(codex.attention, reason)
        }
        XCTAssertEqual(ClaudePermissionRequest(sessionID: "s", tool: "Write", fields: []).reason, .command)
        XCTAssertEqual(ClaudePermissionRequest(sessionID: "s", tool: "AskUserQuestion", fields: []).reason, .question)
    }

    // MARK: Titles

    func testUserTitleWinsOverGeneratedOneInAnyOrder() {
        let generated: [String: Any] = ["type": "ai-title", "aiTitle": "Generated"], own: [String: Any] = ["type": "custom-title", "customTitle": "Mine"]
        XCTAssertEqual(session([generated]).title, "Generated")
        XCTAssertEqual(session([generated, own, generated]).title, "Mine")
        XCTAssertEqual(session([own, ["type": "custom-title", "customTitle": "Renamed"]]).title, "Renamed")
        XCTAssertEqual(session([own, ["type": "custom-title", "customTitle": "  "]]).title, "Mine")
        XCTAssertNil(session([own]).lastActivity, "a title is not activity")
    }

    func testTitleIsOneShortVisibleLine() {
        XCTAssertEqual(SessionTitle.clean(" Fix\n\u{202E}the\tbuild \u{200B} "), "Fix the build")
        XCTAssertEqual(SessionTitle.clean(String(repeating: "a", count: 500))?.count, 160)
        XCTAssertNil(SessionTitle.clean("\u{200B}\n"))
        XCTAssertNil(SessionTitle.clean(nil))
    }

    func testCodexNamesUseTheLastRecordAndFollowChanges() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let names = CodexThreadNames(), file = home.appendingPathComponent("session_index.jsonl")
        let missing = await names.read(home: home)
        XCTAssertTrue(missing.isEmpty)
        try Data("""
        {"id":"a","thread_name":"First","updated_at":"x"}
        broken
        {"id":"b","thread_name":"Other"}
        {"id":"a","thread_name":"Second"}

        """.utf8).write(to: file)
        let first = await names.read(home: home)
        XCTAssertEqual(first, ["a": "Second", "b": "Other"])
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{\"id\":\"b\",\"thread_name\":\"Renamed\"}\n".utf8))
        try handle.close()
        let second = await names.read(home: home)
        XCTAssertEqual(second["b"], "Renamed")
        try Data().write(to: file)
        let empty = await names.read(home: home)
        XCTAssertTrue(empty.isEmpty, "a truncated index invalidates all previous titles")
        try Data(#"{"id":"a","thread_name":"Restored"}"#.utf8).write(to: file)
        let restored = await names.read(home: home)
        XCTAssertEqual(restored, ["a": "Restored"])
        let real = home.appendingPathComponent("real")
        try FileManager.default.moveItem(at: file, to: real)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: real)
        let linked = await names.read(home: home)
        XCTAssertTrue(linked.isEmpty)
    }

    func testOldSilentTurnStaysOutOfYourTurn() {
        var value = CodexSession(id: "old")
        value.lastActivity = start
        let now = start.addingTimeInterval(SessionSections.silentWindow)
        let history = SessionSections(sessions: [value], now: now) { _ in .stale }
        XCTAssertEqual(history.recent.count, 1)
        XCTAssertFalse(history.recent[0].isCheck)
        XCTAssertEqual(history.projects(in: nil).first?.isQuiet, true)
        let fresh = SessionSections(sessions: [value], now: now.addingTimeInterval(-1)) { _ in .stale }
        XCTAssertEqual(fresh.check.first?.isCheck, true)
        XCTAssertEqual(fresh.projects(in: nil).first?.isQuiet, false)
    }

    func testOpenResultSurvivesMarkingSeenUntilCollapsed() throws {
        var result = CodexSession(id: "result")
        result.phase = .completed
        result.stateChangedAt = start
        var seen = SeenTurns(since: start.addingTimeInterval(-1))
        seen.mark([result])
        let reading = SessionSections(sessions: [result], showFinished: false, seen: seen, expanded: [result.identity]) { $0.phase }
        XCTAssertTrue(reading.newResults.isEmpty)
        let project = try XCTUnwrap(reading.projects(in: nil).first)
        XCTAssertFalse(project.isQuiet)
        XCTAssertEqual(project.checkouts.first?.previewRows(recentLimit: 0).first?.id, result.identity)
        XCTAssertFalse(project.rows.contains(where: \.isActionable))
        let collapsed = SessionSections(sessions: [result], showFinished: false, seen: seen) { $0.phase }
        XCTAssertTrue(collapsed.all.isEmpty)
    }

    func testProjectResultsDoNotMarkOtherProjectsSeen() throws {
        let sessions = ["a", "b"].map { name in
            var value = CodexSession(id: name)
            value.projectPath = "/projects/\(name)"
            value.phase = .completed
            value.stateChangedAt = start
            return value
        }
        var seen = SeenTurns(since: start.addingTimeInterval(-60))
        let sections = SessionSections(sessions: sessions, seen: seen) { $0.phase }
        let project = try XCTUnwrap(sections.projects(in: nil).first { $0.title == "b" })
        seen.mark(project.rows.filter(\.isNew).map(\.session))
        XCTAssertEqual(sessions.filter(seen.isNew).map(\.id), ["a"])
    }

    // MARK: Seen

    func testMarkBelongsToOneTurn() throws {
        var value = CodexSession(id: "a")
        value.phase = .completed
        value.stateChangedAt = start
        var seen = SeenTurns(since: start.addingTimeInterval(-60))
        XCTAssertTrue(seen.isNew(value))
        seen.mark([value])
        XCTAssertFalse(seen.isNew(value))
        XCTAssertFalse(try JSONDecoder().decode(SeenTurns.self, from: JSONEncoder().encode(seen)).isNew(value))
        value.stateChangedAt = start.addingTimeInterval(30)
        XCTAssertTrue(seen.isNew(value), "the next finished turn is new again")
        value.phase = .interrupted
        XCTAssertFalse(seen.isNew(value))
        value.phase = .completed
        XCTAssertFalse(SeenTurns(since: start.addingTimeInterval(60)).isNew(value), "finished before the first launch")
    }

    func testOldMarksAreForgottenWithoutBecomingNew() {
        var seen = SeenTurns(since: start)
        let sessions = (1...450).map { index -> CodexSession in
            var value = CodexSession(id: "\(index)")
            value.phase = .completed
            value.stateChangedAt = start.addingTimeInterval(Double(index))
            return value
        }
        seen.mark(sessions)
        XCTAssertFalse(sessions.contains(where: seen.isNew))
    }
}
