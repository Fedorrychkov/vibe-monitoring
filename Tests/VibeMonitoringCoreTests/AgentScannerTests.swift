import Foundation
import XCTest
@testable import VibeMonitoringCore

final class AgentScannerTests: XCTestCase {
    var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private func line(_ object: [String: Any]) throws -> Data {
        var data = try JSONSerialization.data(withJSONObject: object)
        data.append(10)
        return data
    }

    private func write(_ lines: [[String: Any]], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try lines.map(line).reduce(Data(), +).write(to: url)
    }

    private func append(_ lines: [[String: Any]], to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        for value in lines { try handle.write(contentsOf: line(value)) }
        try handle.close()
    }

    private func user(_ text: Any, at time: String, extra: [String: Any] = [:]) -> [String: Any] {
        ["type": "user", "timestamp": "2026-01-01T12:00:\(time)Z", "cwd": "/demo/billing", "entrypoint": "cli",
         "uuid": UUID().uuidString, "message": ["role": "user", "content": text]].merging(extra) { $1 }
    }

    private func assistant(_ id: String, stop: String?, at time: String, input: Int = 10, output: Int = 5,
                           blocks: [[String: Any]] = [["type": "text", "text": "done"]]) -> [String: Any] {
        var message: [String: Any] = ["id": id, "model": "example-model", "role": "assistant", "content": blocks,
                                      "usage": ["input_tokens": input, "cache_read_input_tokens": 100,
                                                "cache_creation_input_tokens": 20, "output_tokens": output]]
        message["stop_reason"] = stop ?? NSNull()
        return ["type": "assistant", "timestamp": "2026-01-01T12:00:\(time)Z", "cwd": "/demo/billing", "message": message]
    }

    // MARK: Claude Code

    var claudeJournal: URL { directory.appendingPathComponent("projects/-demo-billing/session-1.jsonl") }

    func testClaudeTurnLifecycleUsageAndMetadata() async throws {
        try write([
            ["type": "mode", "mode": "default", "sessionId": "session-1"],
            user("Fix the bug", at: "00"),
            assistant("msg-1", stop: "tool_use", at: "01", blocks: [["type": "tool_use", "name": "Bash"]]),
            user([["type": "tool_result", "content": "ok"]], at: "02"),
        ], to: claudeJournal)
        let scanner = ClaudeScanner(format: ClaudeJournalFormat())
        let first = await scanner.scan(home: directory)
        let running = try XCTUnwrap(first.sessions.first)
        XCTAssertEqual(running.agent, .claude)
        XCTAssertEqual(running.id, "session-1")
        XCTAssertEqual(running.phase, .running)
        XCTAssertEqual(running.projectName, "billing")
        XCTAssertEqual(running.model, "example-model")
        XCTAssertEqual(running.origin, "Claude Code · cli")
        XCTAssertEqual(running.usage?.input, 130)
        XCTAssertEqual(running.usage?.cachedInput, 100)

        // Two content blocks of the same API message repeat its usage; they count once.
        try append([
            assistant("msg-2", stop: nil, at: "03", output: 1, blocks: [["type": "thinking"]]),
            assistant("msg-2", stop: "end_turn", at: "05", output: 7),
            ["type": "system", "subtype": "stop_hook_summary", "timestamp": "2026-01-01T12:00:06Z"],
        ], to: claudeJournal)
        let scanned1 = await scanner.scan(home: directory).sessions.first
        let done = try XCTUnwrap(scanned1)
        XCTAssertEqual(done.phase, .completed)
        XCTAssertEqual(done.turnDuration, 5)
        XCTAssertEqual(done.usage?.input, 260)
        XCTAssertEqual(done.usage?.output, 12)
        XCTAssertEqual(done.usage?.total, 272)
        XCTAssertEqual(done.isPartialHistory, false)
    }

    func testClaudeInterruptsQuestionsAndLocalCommands() async throws {
        try write([
            user("Start", at: "00"),
            user([["type": "text", "text": "[Request interrupted by user]"]], at: "01"),
        ], to: claudeJournal)
        let scanner = ClaudeScanner(format: ClaudeJournalFormat())
        let scanned2 = await scanner.scan(home: directory).sessions.first
        XCTAssertEqual(scanned2?.phase, .interrupted)

        try append([user("<command-name>/model</command-name>", at: "02"),
                    user("Caveat", at: "03", extra: ["isMeta": true])], to: claudeJournal)
        let scanned3 = await scanner.scan(home: directory).sessions.first
        XCTAssertEqual(scanned3?.phase, .interrupted)

        try append([user("Plan it", at: "04"),
                    assistant("msg-3", stop: "tool_use", at: "05", blocks: [["type": "tool_use", "name": "AskUserQuestion"]])],
                   to: claudeJournal)
        let scanned4 = await scanner.scan(home: directory).sessions.first
        XCTAssertEqual(scanned4?.phase, .attention)
        try append([user([["type": "tool_result", "content": "answer"]], at: "06")], to: claudeJournal)
        let scanned5 = await scanner.scan(home: directory).sessions.first
        XCTAssertEqual(scanned5?.phase, .running)
    }

    func testClaudeSidechainAndSubagentFilesAreNotSessions() async throws {
        try write([
            user("Main", at: "00"),
            assistant("main", stop: "end_turn", at: "01"),
            assistant("side", stop: "tool_use", at: "02", blocks: [["type": "tool_use", "name": "Bash"]]).merging(["isSidechain": true]) { $1 },
        ], to: claudeJournal)
        try write([user("Sub", at: "00")],
                  to: directory.appendingPathComponent("projects/-demo-billing/session-1/subagents/agent-1.jsonl"))
        let snapshot = await ClaudeScanner(format: ClaudeJournalFormat()).scan(home: directory)
        XCTAssertEqual(snapshot.sessions.count, 1)
        XCTAssertEqual(snapshot.sessions.first?.phase, .completed)
    }

    func testClaudeBackgroundAgentKeepsFinishedSessionRunning() async throws {
        let start = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-01-01T12:00:00Z"))
        let subagents = directory.appendingPathComponent("projects/-demo-billing/session-1/subagents")
        func agent(_ id: String, meta: [String: Any], writtenAt offset: TimeInterval) throws {
            let transcript = subagents.appendingPathComponent("agent-\(id).jsonl")
            try write([user("Build the app", at: "00")], to: transcript)
            try JSONSerialization.data(withJSONObject: meta).write(to: subagents.appendingPathComponent("agent-\(id).meta.json"))
            try FileManager.default.setAttributes([.modificationDate: start.addingTimeInterval(offset)], ofItemAtPath: transcript.path)
        }
        try write([
            user("Ship it", at: "00"),
            assistant("main", stop: "end_turn", at: "05"),
        ], to: claudeJournal)
        let background: [String: Any] = ["agentType": "general-purpose", "requestShape": "background"]
        try agent("live", meta: background, writtenAt: 300)
        try agent("done", meta: background.merging(["finished": true]) { $1 }, writtenAt: 300)
        try agent("stopped", meta: background.merging(["stoppedByUser": true]) { $1 }, writtenAt: 300)
        try agent("inline", meta: ["requestShape": "foreground"], writtenAt: 300)
        try agent("unknown", meta: [:], writtenAt: 300)
        try agent("unsupported", meta: ["requestShape": "other"], writtenAt: 300)
        try agent("gone", meta: background, writtenAt: 300 - ClaudeJournalFormat.backgroundAgentWindow - 600)
        try agent("notified", meta: background, writtenAt: 2)

        let scanner = ClaudeScanner(format: ClaudeJournalFormat())
        let now = start.addingTimeInterval(360)
        let runningScan = await scanner.scan(home: directory, now: now).sessions.first
        let running = try XCTUnwrap(runningScan)
        XCTAssertEqual(running.phase, .running)
        XCTAssertEqual(running.backgroundAgents, 2, "live and notified (not yet notified in the transcript)")
        XCTAssertEqual(running.lastActivity, start.addingTimeInterval(300))
        XCTAssertEqual(running.displayPhase(at: now), .running)

        // The notification for "notified" arrives after its last write; "live" goes quiet past the window.
        try append([
            user("<task-notification>\n<task-id>notified</task-id>\n<status>completed</status>\n</task-notification>", at: "10"),
            assistant("main-2", stop: "end_turn", at: "12"),
        ], to: claudeJournal)
        let oneScan = await scanner.scan(home: directory, now: now).sessions.first
        let one = try XCTUnwrap(oneScan)
        XCTAssertEqual(one.backgroundAgents, 1)
        let later = start.addingTimeInterval(300 + ClaudeJournalFormat.backgroundAgentWindow + 1)
        let finishedScan = await scanner.scan(home: directory, now: later).sessions.first
        let finished = try XCTUnwrap(finishedScan)
        XCTAssertEqual(finished.phase, .completed)
        XCTAssertEqual(finished.backgroundAgents, 0)
    }

    func testClaudeForegroundAndBackgroundSubagentsUseTranscriptCompletion() async throws {
        let start = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-01-01T12:00:00Z"))
        let subagents = directory.appendingPathComponent("projects/-demo-billing/session-1/subagents")
        func agent(_ id: String, kind: String, finished: Bool = false, stop: String) throws -> URL {
            let transcript = subagents.appendingPathComponent("agent-\(id).jsonl")
            try write([
                user("Work", at: "00"),
                assistant("step", stop: stop, at: "02").merging(["isSidechain": true]) { $1 },
            ], to: transcript)
            try JSONSerialization.data(withJSONObject: ["requestShape": kind, "finished": finished])
                .write(to: transcript.deletingPathExtension().appendingPathExtension("meta.json"))
            try FileManager.default.setAttributes([.modificationDate: start.addingTimeInterval(300)], ofItemAtPath: transcript.path)
            return transcript
        }
        try write([user("Start", at: "00"), assistant("parent", stop: "end_turn", at: "05")], to: claudeJournal)
        let liveForeground = try agent("foreground-live", kind: "foreground", stop: "tool_use")
        let liveBackground = try agent("background-live", kind: "background", stop: "tool_use")
        _ = try agent("foreground-completed", kind: "foreground", stop: "end_turn")
        _ = try agent("background-completed", kind: "background", stop: "end_turn")
        _ = try agent("metadata-finished", kind: "foreground", finished: true, stop: "tool_use")

        let scanner = ClaudeScanner(format: ClaudeJournalFormat())
        let now = start.addingTimeInterval(360)
        let first = await scanner.scan(home: directory, now: now)
        let running = try XCTUnwrap(first.sessions.first)
        XCTAssertEqual(first.sessions.count, 1, "Subagents stay attached to their parent")
        XCTAssertEqual(running.foregroundAgents, 1)
        XCTAssertEqual(running.backgroundAgents, 1)
        XCTAssertEqual(running.activeSubagentCount, 2)
        XCTAssertEqual(running.phase, .running)

        // The parent file does not change; ending a child must still be noticed on the next scan.
        try append([assistant("done", stop: "end_turn", at: "08")], to: liveForeground)
        try FileManager.default.setAttributes([.modificationDate: start.addingTimeInterval(320)], ofItemAtPath: liveForeground.path)
        let second = await scanner.scan(home: directory, now: now)
        XCTAssertEqual(second.sessions.first?.foregroundAgents, 0)
        XCTAssertEqual(second.sessions.first?.activeSubagentCount, 1)
        try append([assistant("done", stop: "end_turn", at: "09")], to: liveBackground)
        try FileManager.default.setAttributes([.modificationDate: start.addingTimeInterval(330)], ofItemAtPath: liveBackground.path)
        let third = await scanner.scan(home: directory, now: now)
        XCTAssertEqual(third.sessions.first?.activeSubagentCount, 0)
        XCTAssertEqual(third.sessions.first?.phase, .completed)
    }

    func testClaudeLongTurnBeforeTailIsRecoveredWithoutDoubleCountingUsage() async throws {
        try write([
            user("Long task", at: "00"),
            assistant("a", stop: "tool_use", at: "01", blocks: [["type": "tool_use", "name": "Bash"]]),
            user([["type": "tool_result", "content": String(repeating: "x", count: 20_000)]], at: "02"),
            assistant("b", stop: "tool_use", at: "03", input: 1, output: 1, blocks: [["type": "tool_use", "name": "Bash"]]),
        ], to: claudeJournal)
        let scanned6 = await ClaudeScanner(format: ClaudeJournalFormat(), tailBytes: 1024).scan(home: directory).sessions.first
        let session = try XCTUnwrap(scanned6)
        XCTAssertEqual(session.phase, .running)
        XCTAssertEqual(session.isPartialHistory, true)
        XCTAssertNotNil(session.activeTurnID)
        // Only message "b" is inside the tail; the recovered prompt carries no usage.
        XCTAssertEqual(session.usage?.total, 122)
    }

    // MARK: Cursor

    private func cursorFormat(_ path: String? = "/demo/landing") -> CursorJournalFormat {
        CursorJournalFormat(quietPeriod: 20, abandonedAfter: 600, resolveWorkspace: { _ in path })
    }

    private var cursorJournal: URL {
        directory.appendingPathComponent("projects/demo-landing/agent-transcripts/abc/abc.jsonl")
    }

    private func touch(_ url: URL, _ date: Date) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    func testCursorStatusIsInferredFromLastRecordAndQuietPeriod() async throws {
        let now = Date()
        try write([["role": "user", "message": ["content": [["type": "text", "text": "Hi"]]]],
                   ["role": "assistant", "message": ["content": [["type": "tool_use", "name": "Shell"]]]]], to: cursorJournal)
        try touch(cursorJournal, now.addingTimeInterval(-30))
        let scanner = CursorScanner(format: cursorFormat())
        let scanned7 = await scanner.scan(home: directory, now: now).sessions.first
        let working = try XCTUnwrap(scanned7)
        XCTAssertEqual(working.agent, .cursor)
        XCTAssertEqual(working.phase, .running)
        XCTAssertEqual(working.projectName, "landing")
        XCTAssertNil(working.usage)

        try append([["role": "assistant", "message": ["content": [["type": "text", "text": "Done"]]]]], to: cursorJournal)
        try touch(cursorJournal, now.addingTimeInterval(-5))
        let scanned8 = await scanner.scan(home: directory, now: now).sessions.first
        XCTAssertEqual(scanned8?.phase, .running)
        // Unchanged file, later scan: the quiet period has passed.
        let scanned9 = await scanner.scan(home: directory, now: now.addingTimeInterval(30)).sessions.first
        XCTAssertEqual(scanned9?.phase, .completed)

        try append([["role": "user", "message": ["content": [["type": "text", "text": "More"]]]]], to: cursorJournal)
        try touch(cursorJournal, now.addingTimeInterval(-700))
        let scanned10 = await scanner.scan(home: directory, now: now).sessions.first
        XCTAssertEqual(scanned10?.phase, .unknown)
    }

    func testCursorTurnEndedMarkerAndPathFilters() async throws {
        try write([["role": "user", "message": ["content": [["type": "text", "text": "Hi"]]]],
                   ["type": "turn_ended", "status": "success"]], to: cursorJournal)
        try write([["role": "user", "message": ["content": []]]],
                  to: directory.appendingPathComponent("projects/demo-landing/agent-transcripts/abc/subagents/s.jsonl"))
        try write([["role": "user", "message": ["content": []]]],
                  to: directory.appendingPathComponent("projects/demo-landing/canvases/c.jsonl"))
        let scanner = CursorScanner(format: cursorFormat(nil))
        let snapshot = await scanner.scan(home: directory)
        XCTAssertEqual(snapshot.sessions.count, 1)
        XCTAssertEqual(snapshot.sessions.first?.phase, .completed)
        XCTAssertEqual(snapshot.sessions.first?.projectName, "landing")

        try append([["role": "user", "message": ["content": [["type": "text", "text": "Again"]]]],
                    ["type": "turn_ended", "status": "aborted"]], to: cursorJournal)
        let scanned11 = await scanner.scan(home: directory).sessions.first
        XCTAssertEqual(scanned11?.phase, .interrupted)
    }

    func testCursorWorkspaceResolutionHandlesDashedNames() throws {
        let root = directory.appendingPathComponent("a-b/c/my-app")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let encoded = root.path.dropFirst().replacingOccurrences(of: "/", with: "-")
        XCTAssertEqual(CursorJournalFormat.resolveWorkspace(encoded), root.path)
        XCTAssertNil(CursorJournalFormat.resolveWorkspace(encoded + "-missing"))
        XCTAssertNil(CursorJournalFormat.resolveWorkspace("a--..-b"))
    }

    func testCursorWorkspaceResolutionRejectsAmbiguousPaths() throws {
        let dashed = directory.appendingPathComponent("a-b/work")
        let nested = directory.appendingPathComponent("a/b/work")
        try FileManager.default.createDirectory(at: dashed, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let encoded = dashed.path.dropFirst().replacingOccurrences(of: "/", with: "-")
        XCTAssertNil(CursorJournalFormat.resolveWorkspace(encoded))
    }

    func testTailOnlyFormatDoesNotReadBackThroughOldHistory() async throws {
        let file = directory.appendingPathComponent("history.jsonl")
        try write((0..<100).map { _ in ["padding": String(repeating: "x", count: 100)] }
                  + [["done": true]], to: file)
        let calls = ReverseCalls()
        let scanner = JournalScanner(format: TailOnlyFormat(calls: calls), tailBytes: 1024)
        let session = await scanner.scan(home: directory).sessions.first
        XCTAssertEqual(session?.phase, .completed)
        XCTAssertTrue(session?.isPartialHistory == true)
        XCTAssertEqual(calls.count, 0, "A format with no turn-start markers only needs its bounded tail")
    }

    // MARK: Merging

    func testSessionIdentitySeparatesAgentsWithoutChangingRawIDs() {
        let sessions = AgentKind.allCases.map { CodexSession(id: "same-session", agent: $0) }
        XCTAssertEqual(Set(sessions.map(\.identity)).count, AgentKind.allCases.count)
        XCTAssertTrue(sessions.allSatisfy { $0.id == "same-session" && $0.shortID == "same-ses" })
    }

    func testClaudeOversizedUsageIsIgnoredWithoutLosingLifecycle() async throws {
        try write([user("Start", at: "00"), assistant("invalid", stop: "end_turn", at: "01", input: Int.max)],
                  to: claudeJournal)
        let scanner = ClaudeScanner(format: ClaudeJournalFormat())
        let invalid = await scanner.scan(home: directory).sessions.first
        XCTAssertNil(invalid?.usage)
        XCTAssertEqual(invalid?.phase, .completed)
        try append([assistant("largest", stop: "tool_use", at: "02", input: Int.max - 120, output: 0),
                    assistant("overflow", stop: "end_turn", at: "03")], to: claudeJournal)
        let full = await scanner.scan(home: directory).sessions.first
        XCTAssertEqual(full?.usage?.total, Int64.max)
        XCTAssertEqual(full?.phase, .completed)
    }

    func testMergeHidesMissingAgentsUnlessRequested() async {
        let missing = directory.appendingPathComponent("missing")
        let parts = [await CodexScanner().scan(home: missing),
                     await ClaudeScanner(format: ClaudeJournalFormat()).scan(home: missing),
                     await CursorScanner(format: cursorFormat()).scan(home: missing)]
        let quiet = ScanSnapshot.merged(parts)
        XCTAssertNil(quiet.issue)
        XCTAssertEqual(quiet.unavailable, [.codex, .claude, .cursor])
        XCTAssertNotNil(ScanSnapshot.merged(parts, reportMissing: [.codex]).issue)
        let failure = ScanSnapshot(issue: "Some local journals could not be read.")
        XCTAssertEqual(ScanSnapshot.merged(parts + [failure]).issue, failure.issue)
    }
}

private final class ReverseCalls: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.lock(); defer { lock.unlock() }; return value }
    func record() { lock.lock(); defer { lock.unlock() }; value += 1 }
}

private struct TailOnlyFormat: JournalFormat {
    let calls: ReverseCalls
    var agent: AgentKind { .cursor }
    var missingIssue: String { "Missing fixture" }
    func root(home: URL) -> URL { home }
    func includes(_ components: [String]) -> Bool { true }
    func makeSession(for file: URL, components: [String]) -> CodexSession { .init(id: "fixture", agent: .cursor) }
    func initialState() {}
    func apply(_ line: Data, to session: inout CodexSession, state: inout Void) {
        if let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any], json["done"] as? Bool == true {
            session.phase = .completed
        }
    }
    func turnEvent(in line: Data) -> Bool? { calls.record(); return nil }
}

extension AgentScannerTests {
    func testCursorResolvesDottedHomeUnlessAnotherExistingPathMatches() throws {
        // macOS may put underscores in the random temporary directory name.
        // Encode the whole prefix and place both conflicting paths under the same home.
        let home = directory.appendingPathComponent("temp_folder/dev.user")
        let root = home.appendingPathComponent("projects/demo-app")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let prefix = directory.path.dropFirst().replacingOccurrences(of: "[^a-zA-Z0-9-]", with: "-", options: .regularExpression)
        let encoded = prefix + "-temp-folder-dev-user-projects-demo-app"
        XCTAssertEqual(CursorJournalFormat.resolveWorkspace(encoded, home: home), root.path)
        let other = home.appendingPathComponent("projects/demo/app")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        XCTAssertNil(CursorJournalFormat.resolveWorkspace(encoded, home: home))
    }
}
