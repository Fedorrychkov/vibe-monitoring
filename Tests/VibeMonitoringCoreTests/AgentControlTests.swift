import XCTest
@testable import VibeMonitoringCore

final class AgentControlTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        // Short: a Unix socket path holds about 100 bytes. The apostrophe checks shell quoting.
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("v'\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

    private func input(tool: String = "Bash", _ toolInput: [String: Any] = ["command": "rm -rf build", "description": "Clean"]) -> Data {
        try! JSONSerialization.data(withJSONObject: ["hook_event_name": "PermissionRequest", "session_id": "abc", "cwd": "/work/api",
                                                     "tool_name": tool, "tool_input": toolInput], options: .prettyPrinted)
    }

    // MARK: Request

    func testRequestShowsTheWholeInputCommandFirst() throws {
        let request = try XCTUnwrap(ClaudePermissionRequest(hookInput: input()))
        XCTAssertEqual(request.fields.map(\.name), ["command", "description"])
        XCTAssertEqual(request.fields.first?.value, "rm -rf build")
        XCTAssertEqual(request.identity, "claude:abc")
        XCTAssertEqual(request.projectName, "api")
        XCTAssertTrue(request.isDecidable)
    }

    func testQuestionsPlansAndLongInputAreLeftToTheAgent() throws {
        for tool in ["AskUserQuestion", "ExitPlanMode"] {
            XCTAssertFalse(try XCTUnwrap(ClaudePermissionRequest(hookInput: input(tool: tool))).isDecidable)
        }
        let long = try XCTUnwrap(ClaudePermissionRequest(hookInput: input(["command": String(repeating: "a", count: 7_000)])))
        XCTAssertFalse(long.isDecidable)
        XCTAssertEqual(long.fields[0].value.count, 7_000)
        XCTAssertFalse(try XCTUnwrap(ClaudePermissionRequest(hookInput: input([:]))).isDecidable)
    }

    func testInvisibleCharactersAreSpelledOut() throws {
        let request = try XCTUnwrap(ClaudePermissionRequest(hookInput: input(["command": "ls \u{202E}x\u{200B}\u{1B}[2K\nnext\r"])))
        XCTAssertEqual(request.fields[0].value, "ls \\u{202e}x\\u{200b}\\u{1b}[2K\nnext\\u{d}")
    }

    func testOtherEventsAreNotRequests() {
        XCTAssertNil(ClaudePermissionRequest(hookInput: Data(#"{"hook_event_name":"Stop","session_id":"a","tool_name":"Bash"}"#.utf8)))
        XCTAssertNil(ClaudePermissionRequest(hookInput: Data("nope".utf8)))
    }

    // MARK: Hook script and server

    private final class Events: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [ClaudePermissionServer.Event] = []
        func add(_ event: ClaudePermissionServer.Event) { lock.withLock { list.append(event) } }
        var requests: [ClaudePermissionRequest] { lock.withLock { list.compactMap { if case .received(let value) = $0 { return value } else { return nil } } } }
        var ended: [UUID] { lock.withLock { list.compactMap { if case .ended(let id) = $0 { return id } else { return nil } } } }
    }

    private func hook() throws -> ClaudePermissionHook {
        let hook = ClaudePermissionHook(claudeHome: directory.appendingPathComponent("home"), supportDirectory: directory)
        try hook.install()
        return hook
    }

    /// Runs the installed command the way Claude Code does.
    private func run(_ hook: ClaudePermissionHook, _ data: Data) throws -> (Process, Pipe) {
        let process = Process(), stdin = Pipe(), stdout = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", hook.command]
        process.standardInput = stdin
        process.standardOutput = stdout
        try process.run()
        try stdin.fileHandleForWriting.write(contentsOf: data)
        try stdin.fileHandleForWriting.close()
        return (process, stdout)
    }

    private func wait(_ seconds: TimeInterval = 5, for condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if condition() { return true }; usleep(20_000) }
        return condition()
    }

    private func result(_ run: (Process, Pipe)) throws -> (Int32, String) {
        let data = try run.1.fileHandleForReading.readToEnd() ?? Data()
        run.0.waitUntilExit()
        return (run.0.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    func testDecisionsReachTheHook() throws {
        let hook = try hook(), events = Events()
        let server = ClaudePermissionServer(socketURL: hook.socketURL) { events.add($0) }
        try server.start()
        defer { server.stop() }
        for (index, (decision, behavior)) in [(ClaudePermissionDecision.allowOnce, "allow"), (.deny, "deny")].enumerated() {
            let running = try run(hook, input())
            XCTAssertTrue(wait { events.requests.count == index + 1 })
            XCTAssertTrue(server.answer(events.requests[index].id, decision))
            XCTAssertFalse(server.answer(events.requests[index].id, .allowOnce), "an answer counts once")
            let (status, output) = try result(running)
            XCTAssertEqual(status, 0)
            let object = try JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any]
            let specific = object?["hookSpecificOutput"] as? [String: Any]
            XCTAssertEqual(specific?["hookEventName"] as? String, "PermissionRequest")
            XCTAssertEqual((specific?["decision"] as? [String: Any])?["behavior"] as? String, behavior)
        }
        XCTAssertEqual(events.ended, events.requests.map(\.id))
    }

    func testNoAnswerMeansNoDecision() throws {
        let hook = try hook(), events = Events()
        let absent = try result(run(hook, input()))
        XCTAssertEqual(absent.0, 0); XCTAssertEqual(absent.1, "")

        let server = ClaudePermissionServer(socketURL: hook.socketURL, answerWindow: 1) { events.add($0) }
        try server.start()
        let timedOut = try result(run(hook, input()))
        XCTAssertEqual(timedOut.0, 0); XCTAssertEqual(timedOut.1, "")
        XCTAssertFalse(server.answer(events.requests[0].id, .allowOnce))

        let question = try result(run(hook, input(tool: "AskUserQuestion")))
        XCTAssertEqual(question.1, "")
        XCTAssertEqual(events.requests.last?.tool, "AskUserQuestion")
        let garbage = try result(run(hook, Data("garbage".utf8)))
        XCTAssertEqual(garbage.0, 0); XCTAssertEqual(garbage.1, "")

        let stopped = try run(hook, input())
        XCTAssertTrue(wait { events.requests.count == 3 })
        server.stop()
        let last = try result(stopped)
        XCTAssertEqual(last.0, 0); XCTAssertEqual(last.1, "")
        XCTAssertFalse(FileManager.default.fileExists(atPath: hook.socketURL.path))
    }

    func testLateClickBeforeNextCleanup() throws {
        let hook = try hook(), events = Events()
        let server = ClaudePermissionServer(socketURL: hook.socketURL, answerWindow: 0.1) { events.add($0) }
        try server.start()
        defer { server.stop() }
        let running = try run(hook, input())
        XCTAssertTrue(wait { events.requests.count == 1 })
        let request = try XCTUnwrap(events.requests.first)
        usleep(180_000)
        XCTAssertFalse(server.answer(request.id, .allowOnce))
        XCTAssertEqual(try result(running).1, "")
    }

    func testPromptAnsweredInTheAgentDisappears() throws {
        let hook = try hook(), events = Events()
        let server = ClaudePermissionServer(socketURL: hook.socketURL) { events.add($0) }
        try server.start()
        defer { server.stop() }
        let running = try run(hook, input())
        XCTAssertTrue(wait { events.requests.count == 1 })
        running.0.terminate()
        XCTAssertTrue(wait { events.ended.count == 1 })
        XCTAssertFalse(server.answer(events.requests[0].id, .allowOnce))
    }

    func testSocketIsPrivateAndNotTakenOver() throws {
        let url = directory.appendingPathComponent("claude.sock")
        let first = ClaudePermissionServer(socketURL: url) { _ in }, second = ClaudePermissionServer(socketURL: url) { _ in }
        try first.start()
        defer { first.stop() }
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode.map { $0 & 0o077 }, 0)
        XCTAssertThrowsError(try second.start())
        let file = directory.appendingPathComponent("file.sock")
        try Data("keep".utf8).write(to: file)
        XCTAssertThrowsError(try ClaudePermissionServer(socketURL: file) { _ in }.start())
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "keep")
    }

    // MARK: Settings

    func testInstallKeepsOtherSettingsAndUninstallRestoresThem() throws {
        let home = directory.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let url = home.appendingPathComponent("settings.json")
        let original = #"{"env":{"A":"b"},"hooks":{"Stop":[{"hooks":[{"type":"command","command":"x"}]}],"PermissionRequest":[{"matcher":"Bash","hooks":[{"type":"command","command":"mine"}]}]},"statusLine":{"type":"command","command":"s"}}"#
        try Data(original.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        let hook = try hook()
        try hook.install()
        XCTAssertTrue(hook.isInstalled)
        let changed = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        XCTAssertEqual(((changed["hooks"] as? [String: Any])?["PermissionRequest"] as? [Any])?.count, 2, "installing twice adds one entry")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(try String(contentsOf: hook.backupURL, encoding: .utf8), original)
        try hook.uninstall()
        XCTAssertFalse(hook.isInstalled)
        let restored = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! NSDictionary
        XCTAssertEqual(restored, try JSONSerialization.jsonObject(with: Data(original.utf8)) as! NSDictionary)
    }

    func testInstallRefusesSettingsItDoesNotUnderstand() throws {
        let home = directory.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let url = home.appendingPathComponent("settings.json")
        for text in ["{ // comment\n}", #"{"hooks":[]}"#, #"{"hooks":{"PermissionRequest":"x"}}"#] {
            try Data(text.utf8).write(to: url)
            XCTAssertThrowsError(try hook())
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), text)
        }
    }

    func testUninstallOfTheOnlyHookLeavesNoEmptySections() throws {
        let hook = try hook()
        try hook.uninstall()
        let settings = try JSONSerialization.jsonObject(with: Data(contentsOf: hook.settingsURL)) as? [String: Any]
        XCTAssertEqual(settings?.count, 0)
    }

    // MARK: Actions

    private func session(_ agent: AgentKind, _ id: String, path: String? = "/work/a'b") -> CodexSession {
        var value = CodexSession(id: id, agent: agent)
        value.projectPath = path
        return value
    }

    private let uuid = "019b0000-0000-7000-8000-000000000001"

    func testResumeScriptRunsInTheProjectWithQuotedArguments() throws {
        let project = directory.appendingPathComponent("it's here")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let text = try XCTUnwrap(AgentActions.resumeScript(for: session(.codex, uuid, path: project.path), executable: "/usr/bin/env", codexHome: "/c x"))
        // `env` in place of the agent: it fails to run "resume", which is enough to see where and how it was called.
        let script = directory.appendingPathComponent("resume.command")
        try text.replacingOccurrences(of: "exec '/usr/bin/env'", with: "pwd; echo \"$CODEX_HOME\"; echo").write(to: script, atomically: true, encoding: .utf8)
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh"); process.arguments = [script.path]; process.standardOutput = pipe
        try process.run()
        let output = String(decoding: try pipe.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
        XCTAssertTrue(output.contains("it's here"), output)
        XCTAssertTrue(output.contains("resume \(uuid)"), output)
        XCTAssertFalse(FileManager.default.fileExists(atPath: script.path))
    }

    func testUnsafeIDsAndUnsupportedAgentsGetNoCommand() {
        for id in ["", "-x", "a b", "a;b", "$(x)", "../a", "a\nb", "é"] { XCTAssertNil(AgentActions.resumeArguments(for: session(.claude, id)), id) }
        XCTAssertNil(AgentActions.resumeArguments(for: session(.gemini, uuid)))
        XCTAssertNil(AgentActions.resumeScript(for: session(.claude, uuid, path: nil), executable: "/x"))
        XCTAssertNil(AgentActions.codexLink(for: session(.codex, "rollout-1")))
        XCTAssertNil(AgentActions.codexLink(for: session(.claude, uuid)))
        XCTAssertEqual(AgentActions.codexLink(for: session(.codex, uuid))?.absoluteString, "codex://threads/\(uuid)")
    }

    func testQueueArguments() {
        XCTAssertEqual(AgentActions.codexQueueArguments(for: session(.codex, uuid), message: " --help\n", resume: true),
                       ["queue", "--thread", uuid, "--message=--help", "--resume"])
        XCTAssertNil(AgentActions.codexQueueArguments(for: session(.codex, uuid), message: "  ", resume: false))
        XCTAssertNil(AgentActions.codexQueueArguments(for: session(.claude, uuid), message: "x", resume: false))
    }

    func testOpenClaudeSessionsRefusesUnknownOutput() {
        XCTAssertEqual(AgentActions.openClaudeSessions(Data(#"[{"sessionId":"a","pid":1}]"#.utf8)), ["a"])
        XCTAssertEqual(AgentActions.openClaudeSessions(Data("[]".utf8)), [])
        XCTAssertNil(AgentActions.openClaudeSessions(Data(#"[{"id":"a"}]"#.utf8)))
        XCTAssertNil(AgentActions.openClaudeSessions(Data("error".utf8)))
    }

    func testAgentRootsSkipWorkersAndOtherProjects() {
        let samples = [
            ProcessSample(pid: 10, parent: 1, name: "T3 Code", cpu: 0, memory: 0),
            ProcessSample(pid: 11, parent: 10, name: "sh", cpu: 0, memory: 0),
            ProcessSample(pid: 12, parent: 11, name: "claude", directory: "/work/api", agent: .claude, cpu: 0, memory: 0),
            ProcessSample(pid: 13, parent: 12, name: "claude", directory: "/work/api", agent: .claude, cpu: 0, memory: 0),
            ProcessSample(pid: 20, parent: 1, name: "claude", directory: "/work/other", agent: .claude, cpu: 0, memory: 0),
        ]
        XCTAssertEqual(ProcessLoadSnapshot(processes: samples).agentRoots(for: session(.claude, "a", path: "/work/api")), [12])
        XCTAssertEqual(ProcessLoadSnapshot.parent(of: getpid()), getppid())
    }
}
