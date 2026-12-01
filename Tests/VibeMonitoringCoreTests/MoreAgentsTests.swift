import Foundation
import SQLite3
import XCTest
@testable import VibeMonitoringCore

/// Samples follow each agent's source (see the format doc comments); all content is fictional.
final class MoreAgentsTests: XCTestCase {
    var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private func write(_ lines: [[String: Any]], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var data = Data()
        for line in lines {
            data += try JSONSerialization.data(withJSONObject: line)
            data.append(10)
        }
        try data.write(to: url)
    }

    private func append(_ lines: [[String: Any]], to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        for line in lines {
            try handle.write(contentsOf: JSONSerialization.data(withJSONObject: line) + Data([10]))
        }
        try handle.close()
    }

    private func first<F>(_ scanner: JournalScanner<F>) async throws -> CodexSession {
        let snapshot = await scanner.scan(home: directory)
        return try XCTUnwrap(snapshot.sessions.first)
    }

    private func first<F>(_ scanner: DocumentScanner<F>) async throws -> CodexSession {
        let snapshot = await scanner.scan(home: directory)
        return try XCTUnwrap(snapshot.sessions.first)
    }

    // MARK: Gemini CLI

    private var geminiChat: URL { directory.appendingPathComponent("tmp/demo-app/chats/session-2026-12-01T10-15-3f1c2a9e.jsonl") }

    private func geminiReply(_ id: String, at second: Int, tools: [[String: Any]]? = nil, input: Int = 100) -> [String: Any] {
        var message: [String: Any] = [
            "id": id, "timestamp": "2026-12-01T10:15:\(10 + second).000Z", "type": "gemini", "content": "",
            "model": "deepseek-v3", "tokens": ["input": input, "output": 10, "cached": 40, "thoughts": 5, "tool": 0, "total": input + 15],
        ]
        if let tools { message["toolCalls"] = tools }
        return message
    }

    func testGeminiTurnStateDedupAndProjectRoot() async throws {
        try FileManager.default.createDirectory(at: geminiChat.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "/demo/projects/app\n".write(to: directory.appendingPathComponent("tmp/demo-app/.project_root"), atomically: true, encoding: .utf8)
        try write([
            ["sessionId": "3f1c2a9e-5b7d", "projectHash": "abc", "startTime": "2026-12-01T10:15:02.120Z"],
            ["id": "u1", "timestamp": "2026-12-01T10:15:10.000Z", "type": "user", "content": [["text": "List TODOs"]]],
            ["$set": ["lastUpdated": "2026-12-01T10:15:10.001Z"]],
            geminiReply("g1", at: 3),
            geminiReply("g1", at: 3, tools: [["id": "c1", "name": "grep", "status": "scheduled"]]),
        ], to: geminiChat)
        let scanner = GeminiScanner(format: GeminiJournalFormat())
        let running = try await first(scanner)
        XCTAssertEqual(running.agent, .gemini)
        XCTAssertEqual(running.projectPath, "/demo/projects/app")
        XCTAssertEqual(running.model, "deepseek-v3")
        XCTAssertEqual(running.phase, .running, "a scheduled tool call may be waiting for approval or running")
        XCTAssertEqual(running.usage?.input, 100, "a re-appended message is counted once")

        try append([
            geminiReply("g1", at: 3, tools: [["id": "c1", "name": "grep", "status": "success"]]),
            ["id": "u2", "timestamp": "2026-12-01T10:15:15.000Z", "type": "user",
             "content": [["functionResponse": ["id": "c1", "name": "grep", "response": [:]]]]],
            geminiReply("g2", at: 7, input: 200),
        ], to: geminiChat)
        let done = try await first(scanner)
        XCTAssertEqual(done.phase, .completed)
        XCTAssertEqual(done.usage?.input, 300)
        XCTAssertEqual(done.usage?.reasoningOutput, 10)
        XCTAssertEqual(done.activeTurnID, "u1", "tool results are not a new prompt")

        try append([
            ["id": "u3", "timestamp": "2026-12-01T10:16:00.000Z", "type": "user", "content": [["text": "Now fix it"]]],
            ["id": "i1", "timestamp": "2026-12-01T10:16:02.000Z", "type": "info", "content": "Request cancelled."],
        ], to: geminiChat)
        let phase = try await first(scanner).phase
        XCTAssertEqual(phase, .interrupted)

        try append([["$rewindTo": "u3"]], to: geminiChat)
        let rewound = try await first(scanner)
        XCTAssertEqual(rewound.phase, .completed, "rewinding drops the cancelled prompt")
        XCTAssertEqual(rewound.usage?.input, 300)
        XCTAssertEqual(rewound.activeTurnID, "u1")
    }

    func testGeminiRewindAndPatchClearRemovedUsageAndPrompt() async throws {
        try write([
            ["id": "u1", "type": "user", "content": "Hi"], geminiReply("g1", at: 1),
        ], to: geminiChat)
        let scanner = GeminiScanner(format: GeminiJournalFormat())
        let original = try await first(scanner)
        XCTAssertNotNil(original.usage)
        try append([["$rewindTo": "g1"]], to: geminiChat)
        let promptOnly = try await first(scanner)
        XCTAssertNil(promptOnly.usage)
        XCTAssertNil(promptOnly.usageObservedAt)
        XCTAssertEqual(promptOnly.activeTurnID, "u1")
        XCTAssertEqual(promptOnly.phase, .running)
        try append([["$patch": ["removeIds": ["u1"]]]], to: geminiChat)
        let empty = try await first(scanner)
        XCTAssertNil(empty.usage)
        XCTAssertNil(empty.activeTurnID)
        XCTAssertEqual(empty.phase, .unknown)
    }

    func testGeminiIgnoresSubagentChatsAndMissingDirectory() async throws {
        let scanner = GeminiScanner(format: GeminiJournalFormat())
        let missing = await scanner.scan(home: directory)
        XCTAssertEqual(missing.unavailable, [.gemini])
        try write([["id": "u1", "type": "user", "content": "hi"]],
                  to: directory.appendingPathComponent("tmp/demo-app/chats/parent-id/child.jsonl"))
        let subagents = await scanner.scan(home: directory)
        XCTAssertTrue(subagents.sessions.isEmpty)
    }

    // MARK: Qwen Code

    private func qwen(_ type: String, _ extra: [String: Any]) -> [String: Any] {
        ["uuid": UUID().uuidString, "sessionId": "7d0e", "timestamp": "2026-12-01T10:20:00.000Z",
         "type": type, "cwd": "/demo/projects/api", "version": "0.29.1"].merging(extra) { $1 }
    }

    private func lifecycle(_ phase: String, outcome: String? = nil) -> [String: Any] {
        var event: [String: Any] = ["event.name": "request_lifecycle", "phase": phase, "executionId": "ex-1"]
        event["outcome"] = outcome
        return qwen("system", ["subtype": "ui_telemetry", "systemPayload": ["uiEvent": event]])
    }

    func testQwenStateTokensAndCancellation() async throws {
        let chat = directory.appendingPathComponent("projects/-demo-projects-api/chats/7d0e.jsonl")
        try write([
            qwen("user", ["promptId": "p1", "executionContext": ["modelId": "qwen3-coder-plus"],
                          "message": ["role": "user", "parts": [["text": "Read package.json"]]]]),
            lifecycle("started"),
            qwen("assistant", ["model": "qwen3-coder-plus",
                               "message": ["role": "model", "parts": [["functionCall": ["id": "c1", "name": "read_file", "args": [:]]]]],
                               "usageMetadata": ["promptTokenCount": 1000, "candidatesTokenCount": 40,
                                                 "cachedContentTokenCount": 900, "totalTokenCount": 1040]]),
            lifecycle("ended", outcome: "success"),
        ], to: chat)
        let scanner = QwenScanner(format: QwenJournalFormat())
        let running = try await first(scanner)
        XCTAssertEqual(running.projectPath, "/demo/projects/api")
        XCTAssertEqual(running.model, "qwen3-coder-plus")
        XCTAssertEqual(running.phase, .running, "a tool call without a result keeps the turn open")
        XCTAssertEqual(running.activeTurnID, "p1")

        try append([
            qwen("tool_result", ["toolCallResult": ["callId": "c1", "status": "success"]]),
            lifecycle("started"),
            qwen("assistant", ["model": "qwen3-coder-plus", "message": ["role": "model", "parts": [["text": "Named demo."]]],
                               "usageMetadata": ["promptTokenCount": 1100, "candidatesTokenCount": 5, "totalTokenCount": 1105]]),
            lifecycle("ended", outcome: "success"),
        ], to: chat)
        let done = try await first(scanner)
        XCTAssertEqual(done.phase, .completed)
        XCTAssertEqual(done.usage?.input, 2100)
        XCTAssertEqual(done.usage?.cachedInput, 900)
        XCTAssertEqual(done.usage?.output, 45)

        try append([qwen("user", ["promptId": "p2"]), lifecycle("started"), lifecycle("ended", outcome: "cancelled")], to: chat)
        let phase = try await first(scanner).phase
        XCTAssertEqual(phase, .interrupted)
    }

    // MARK: OpenCode

    private func sqlite(_ file: URL, _ statements: [String]) throws {
        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open(file.path, &database), SQLITE_OK)
        defer { sqlite3_close(database) }
        for statement in statements {
            var error: UnsafeMutablePointer<CChar>?
            if sqlite3_exec(database, statement, nil, nil, &error) != SQLITE_OK {
                let message = error.map { String(cString: $0) } ?? "?"
                sqlite3_free(error)
                throw NSError(domain: "sqlite", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
            }
        }
    }

    private let openCodeSchema = [
        "PRAGMA journal_mode=WAL",
        "CREATE TABLE project (id text PRIMARY KEY, worktree text NOT NULL)",
        """
        CREATE TABLE session_v2 (id text PRIMARY KEY, project_id text NOT NULL, parent_id text, directory text NOT NULL,
          title text, version text NOT NULL, model text, tokens_input integer DEFAULT 0 NOT NULL,
          tokens_output integer DEFAULT 0 NOT NULL, tokens_reasoning integer DEFAULT 0 NOT NULL,
          tokens_cache_read integer DEFAULT 0 NOT NULL, tokens_cache_write integer DEFAULT 0 NOT NULL,
          time_created integer NOT NULL, time_updated integer NOT NULL, time_busy integer, time_idle integer,
          idle_outcome text, time_archived integer)
        """,
        "CREATE TABLE session_message (id text PRIMARY KEY, session_id text NOT NULL, type text NOT NULL, seq integer NOT NULL, time_created integer NOT NULL, time_updated integer NOT NULL, data text NOT NULL)",
        "INSERT INTO project VALUES ('p1', '/demo/projects/web')",
    ]

    func testOpenCodeReadsSessionsReadOnly() async throws {
        let home = directory.appendingPathComponent("opencode")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let db = home.appendingPathComponent("opencode.db")
        try sqlite(db, openCodeSchema + [
            """
            INSERT INTO session_v2 (id, project_id, directory, title, version, model, tokens_input, tokens_output,
              tokens_reasoning, tokens_cache_read, tokens_cache_write, time_created, time_updated, time_busy, time_idle, idle_outcome)
            VALUES ('ses_busy', 'p1', '/demo/projects/web', 'Fix login', '1.4.0', '{"id":"llama3.3","providerID":"ollama"}',
              1000, 50, 10, 4000, 200, 1764600000000, 1764600010000, 1764600005000, 1764599000000, 'succeeded')
            """,
            "INSERT INTO session_v2 (id, project_id, directory, version, time_created, time_updated, time_idle, idle_outcome) VALUES ('ses_stop', 'p1', '/demo/projects/web', '1.4.0', 1764500000000, 1764500000000, 1764500001000, 'interrupted')",
            "INSERT INTO session_v2 (id, project_id, parent_id, directory, version, time_created, time_updated) VALUES ('ses_child', 'p1', 'ses_busy', '/demo/projects/web', '1.4.0', 1764600000000, 1764600020000)",
            "INSERT INTO session_message VALUES ('msg_1', 'ses_busy', 'assistant', 1, 1764600011000, 1764600030000, '{}')",
        ])
        let scanner = OpenCodeScanner()
        let snapshot = await scanner.scan(home: home)
        XCTAssertNil(snapshot.issue)
        XCTAssertEqual(snapshot.sessions.map(\.id), ["ses_busy", "ses_stop"], "sub-agent sessions are folded into their parent")
        let busy = snapshot.sessions[0]
        XCTAssertEqual(busy.agent, .opencode)
        XCTAssertEqual(busy.projectPath, "/demo/projects/web")
        XCTAssertEqual(busy.model, "ollama/llama3.3")
        XCTAssertEqual(busy.phase, .running)
        XCTAssertEqual(busy.lastActivity, Date(timeIntervalSince1970: 1_764_600_030), "message writes count as activity")
        XCTAssertEqual(busy.usage?.input, 5200)
        XCTAssertEqual(busy.usage?.cachedInput, 4000)
        XCTAssertEqual(snapshot.sessions[1].phase, .interrupted)

        try sqlite(db, ["UPDATE session_v2 SET time_idle = 1764600040000, idle_outcome = 'failed' WHERE id = 'ses_busy'"])
        let failed = await scanner.scan(home: home)
        XCTAssertEqual(failed.sessions.first?.phase, .attention)
    }

    func testOpenCodeReportsAnUnknownSchemaInsteadOfGuessing() async throws {
        let home = directory.appendingPathComponent("opencode")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try sqlite(home.appendingPathComponent("opencode.db"), ["CREATE TABLE session (id text)"])
        let snapshot = await OpenCodeScanner().scan(home: home)
        XCTAssertTrue(snapshot.sessions.isEmpty)
        XCTAssertNotNil(snapshot.issue)
        XCTAssertTrue(snapshot.unavailable.isEmpty)
    }

    // MARK: Cline and Roo Code

    private func clineTask(editor: String, extensionID: String, id: String, _ messages: [[String: Any]]) throws -> URL {
        let task = directory.appendingPathComponent("Library/Application Support/\(editor)/User/globalStorage/\(extensionID)/tasks/\(id)")
        try FileManager.default.createDirectory(at: task, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: messages).write(to: task.appendingPathComponent("ui_messages.json"))
        return task
    }

    private func request(_ ts: Int, tokensIn: Int = 100, cost: Double? = 0.01, cancel: String? = nil) -> [String: Any] {
        var info: [String: Any] = ["request": "...", "tokensIn": tokensIn, "tokensOut": 20, "cacheWrites": 30, "cacheReads": 400]
        info["cost"] = cost
        info["cancelReason"] = cancel
        let text = String(data: try! JSONSerialization.data(withJSONObject: info), encoding: .utf8)!
        return ["ts": ts, "type": "say", "say": "api_req_started", "text": text]
    }

    func testClineTaskWaitingForApprovalNeedsAttention() async throws {
        let model = ["modelId": "deepseek-chat", "providerId": "deepseek", "mode": "act"]
        _ = try clineTask(editor: "Code", extensionID: "saoudrizwan.claude-dev", id: "1764590000000", [
            ["ts": 1_764_590_000_000, "type": "say", "say": "task", "text": "Add health endpoint", "modelInfo": model],
            request(1_764_590_000_900),
            ["ts": 1_764_590_004_100, "type": "say", "say": "text", "text": "Adding a route.", "partial": false, "modelInfo": model],
            ["ts": 1_764_590_004_800, "type": "ask", "ask": "tool", "text": "{}", "partial": false],
        ])
        let state = directory.appendingPathComponent("Library/Application Support/Code/User/globalStorage/saoudrizwan.claude-dev/state")
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: [["id": "1764590000000", "ts": 1, "task": "Add health endpoint",
                                                     "cwdOnTaskInitialization": "/demo/projects/api", "modelId": "old"]])
            .write(to: state.appendingPathComponent("taskHistory.json"))

        let scanner = ClineTaskScanner(format: ClineTaskFormat())
        let task = try await first(scanner)
        XCTAssertEqual(task.agent, .cline)
        XCTAssertEqual(task.origin, "Cline · Code")
        XCTAssertEqual(task.projectPath, "/demo/projects/api")
        XCTAssertEqual(task.model, "deepseek-chat", "the latest message model wins over the history entry")
        XCTAssertEqual(task.phase, .attention)
        XCTAssertEqual(task.usage?.input, 530)
        XCTAssertEqual(task.usage?.cachedInput, 400)
        XCTAssertEqual(task.usage?.output, 20)
    }

    func testClinePhases() {
        func phase(_ message: [String: Any]) throws -> SessionPhase {
            ClineTaskFormat.phase(try JSONDecoder().decode(ClineMessage.self, from: JSONSerialization.data(withJSONObject: message)))
        }
        XCTAssertEqual(try phase(["type": "ask", "ask": "completion_result", "text": ""]), .completed)
        XCTAssertEqual(try phase(["type": "ask", "ask": "resume_task"]), .interrupted)
        XCTAssertEqual(try phase(["type": "ask", "ask": "command"]), .attention)
        XCTAssertEqual(try phase(["type": "ask", "ask": "followup", "partial": true]), .running, "still streaming")
        XCTAssertEqual(try phase(["type": "ask", "ask": "command_output"]), .running)
        XCTAssertEqual(try phase(["type": "ask", "ask": "api_req_failed"]), .attention)
        XCTAssertEqual(try phase(request(1, cost: nil)), .running, "in flight")
        XCTAssertEqual(try phase(request(1, cancel: "user_cancelled")), .interrupted)
        XCTAssertEqual(try phase(request(1, cancel: "streaming_failed")), .attention)
    }

    func testRooTaskUsesItsHistoryItemAndCheckpointsDoNotChangeState() async throws {
        let task = try clineTask(editor: "Cursor", extensionID: "rooveterinaryinc.roo-cline", id: "019ad3c2-7f10", [
            ["ts": 1_764_591_000_000, "type": "say", "say": "text", "text": "Refactor auth"],
            request(1_764_591_000_200),
            ["ts": 1_764_591_000_400, "type": "say", "say": "completion_result", "text": "Done"],
            ["ts": 1_764_591_000_500, "type": "ask", "ask": "completion_result", "text": ""],
            ["ts": 1_764_591_000_600, "type": "say", "say": "checkpoint_created"],
        ])
        try JSONSerialization.data(withJSONObject: ["id": "019ad3c2-7f10", "task": "Refactor auth", "workspace": "/demo/projects/auth",
                                                    "apiConfigName": "local-ollama"])
            .write(to: task.appendingPathComponent("history_item.json"))
        let session = try await first(ClineTaskScanner(format: ClineTaskFormat()))
        XCTAssertEqual(session.origin, "Roo Code · Cursor")
        XCTAssertEqual(session.projectPath, "/demo/projects/auth")
        XCTAssertEqual(session.model, "local-ollama")
        XCTAssertEqual(session.phase, .completed)
    }

    func testClineSDKSessionsDatabase() async throws {
        let dbDirectory = directory.appendingPathComponent(".cline/data/db")
        try FileManager.default.createDirectory(at: dbDirectory, withIntermediateDirectories: true)
        try sqlite(dbDirectory.appendingPathComponent("sessions.db"), [
            """
            CREATE TABLE sessions (session_id text PRIMARY KEY, source text, pid integer, started_at text, ended_at text,
              exit_code integer, status text, provider text, model text, cwd text, workspace_root text,
              parent_session_id text, is_subagent integer, prompt text, metadata_json text, messages_path text, updated_at text)
            """,
            """
            INSERT INTO sessions VALUES ('1764600000000_a1B2c', 'cli', 1, '2026-12-01T14:40:00.000Z', NULL, NULL, 'running',
              'openrouter', 'qwen/qwen3-coder', '/demo/projects/api', '/demo/projects/api', NULL, 0, 'Fix flaky test',
              '{"title":"Fix flaky test","tokensIn":8200,"tokensOut":640,"cacheReads":0,"cacheWrites":7900}', NULL,
              '2026-12-01T14:41:12.000Z')
            """,
            "INSERT INTO sessions (session_id, status, is_subagent, updated_at) VALUES ('child', 'running', 1, '2026-12-01T14:42:00.000Z')",
        ])
        let snapshot = await ClineSessionScanner().scan(home: directory)
        XCTAssertNil(snapshot.issue)
        let session = try XCTUnwrap(snapshot.sessions.first)
        XCTAssertEqual(snapshot.sessions.count, 1)
        XCTAssertEqual(session.origin, "Cline · cli")
        XCTAssertEqual(session.model, "qwen/qwen3-coder")
        XCTAssertEqual(session.phase, .running)
        XCTAssertEqual(session.usage?.input, 16100)
    }

    func testClineIsAvailableWhenOnlyOneStoreExists() {
        var sdk = ScanSnapshot()
        sdk.sessions = [CodexSession(id: "s", agent: .cline)]
        let merged = ScanSnapshot.merged([ScanSnapshot(issue: "No Cline or Roo Code tasks.", unavailable: [.cline]), sdk])
        XCTAssertTrue(merged.unavailable.isEmpty)
        XCTAssertNil(merged.issue)
    }
}
