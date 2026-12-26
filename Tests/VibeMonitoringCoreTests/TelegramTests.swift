import XCTest
@testable import VibeMonitoringCore

final class TelegramTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 12345)
    let message = #"{"chat":{"type":"private","id":5000000000},"from":{"id":5000000000,"is_bot":false},"date":12345,"text":"/start abc"}"#
    func decode(_ text: String) throws -> TelegramUpdate {
        try JSONDecoder().decode(TelegramUpdate.self, from: Data(("{\"update_id\":42," + text + "}").utf8))
    }
    func testPairOnlyFreshPrivateStartWithMacNonce() throws {
        let start = try decode("\"message\":" + message)
        XCTAssertEqual(start.pairing(code: "abc", expires: now.addingTimeInterval(10), now: now)?.id, 5000000000)
        XCTAssertNil(start.pairing(code: "bad", expires: .distantFuture, now: now))
        XCTAssertNil(start.pairing(code: "abc", expires: now, now: now))
        XCTAssertNil(start.input(owner: 12345, now: now))
        XCTAssertNil(start.input(owner: 5000000000, now: now.addingTimeInterval(301)))
        for (old, new) in [("private","group"), ("false","true"), (#""date""#,#""forward_origin":{},"date""#),
                           (#""id":5000000000,"is_bot""#,#""id":42,"is_bot""#)] {
            let item = try decode("\"message\":" + message.replacingOccurrences(of: old, with: new))
            XCTAssertNil(item.pairing(code: "abc", expires: .distantFuture, now: now))
            XCTAssertNil(item.input(owner: 5000000000, now: now))
        }
    }

    func testCallbackChecksSenderAndDestination() throws {
        let json = #""callback_query":{"data":"key","id":"query","from":{"id":5000000000,"is_bot":false},"message":"# + message + "}"
        let item = try decode(json)
        guard case .button("key", "query") = item.input(owner: 5000000000) else { return XCTFail() }
        XCTAssertNil(item.input(owner: 12))
        XCTAssertNil(try decode(json.replacingOccurrences(of: "private", with: "group")).input(owner: 5000000000))
    }

    func testTokenAndVoiceBoundaries() throws {
        for token in ["", "http://bad", "1234:abcdefghijklmnopqrstu?test", "1234:abcdefghijklmnopqrstu\n"] {
            XCTAssertThrowsError(try TelegramAPI(token: token))
        }
        let client = try TelegramAPI(token: "123456:abcdefghijklmnopqrstuv_01")
        client.cancel()
        for (seconds, bytes, valid) in [(55, 1024, true), (56, 1, false), (1, 4194305, false)] {
            let body = message.dropLast() + ",\"voice\":{\"file_id\":\"abc\",\"duration\":\(seconds),\"file_size\":\(bytes)}}"
            let item = try decode("\"message\":" + body)
            guard case .voice(let voice, _) = item.input(owner: 5000000000, now: now) else { return XCTFail() }
            XCTAssertEqual(voice.supported, valid)
        }
    }

    @MainActor private func page(_ output: TelegramDesk.Output) throws -> TelegramPage {
        guard case .show(let p) = output else { XCTFail("Unexpected action"); throw TelegramAPI.Failure.unavailable }
        XCTAssertLessThanOrEqual(p.text.utf16.count, 4096)
        for b in p.rows.flatMap({ $0 }) { XCTAssertLessThanOrEqual(b.key.utf8.count, 64) }
        return p
    }

    @MainActor func testAllStatusesDoNotGrantContentOrCommands() async throws {
        let d = TelegramDesk()
        var c = TelegramDesk.Context()
        var session = CodexSession(id: "example")
        session.projectPath = "/private/other"
        session.title = "secret title"
        session.model = "secret model"
        session.phase = .running
        session.lastActivity = Date()
        let task = DemoData.tasks().tasks[0]
        c.details = true; c.replies = true; c.manage = true; c.branch = true; c.patches = true
        c.agents = [task.agent]
        c.setProjects(["/selected"], allStatuses: true, sessions: [session], tasks: [task])
        XCTAssertTrue(c.sessions.isEmpty && c.tasks.isEmpty)
        let home = d.home(c)
        XCTAssertTrue(home.text.contains(AppLanguage.current.format("%lld active sessions · %lld need you", 1, 0)))
        let sessions = try page(d.tap(home.rows[0][0].key, c))
        let tasks = try page(d.tap(home.rows[0][1].key, c))
        XCTAssertTrue(sessions.rows[0][0].title.contains("other"))
        let projects = try page(d.input("/new", reply: nil, context: c))
        XCTAssertEqual(projects.rows.count, 2)
        XCTAssertEqual(projects.rows[0][0].title, "selected")
        for (i, list) in [sessions, tasks].enumerated() {
            let status = try page(d.tap(list.rows[0][0].key, c))
            XCTAssertEqual(status.rows.map { $0.map(\.title) },
                           [["Refresh", "Main menu"].map { AppLanguage.current.string($0) }])
            XCTAssertFalse(status.text.contains("secret"))
            XCTAssertFalse(status.text.contains(task.goal))
            XCTAssertFalse(status.text.contains("/private"))
            d.sent(status, id: Int64(i))
            let response = try page(d.input("change files", reply: Int64(i), context: c))
            XCTAssertFalse(response.text.contains("change files"))
            XCTAssertEqual(try page(d.tap(status.rows[0][0].key, c)).text, status.text)
        }
        c.setProjects([], allStatuses: false, sessions: [session], tasks: [task])
        XCTAssertEqual(try page(d.input("/agents", reply: nil, context: c)).rows.count, 1)
        XCTAssertEqual(try page(d.input("/tasks", reply: nil, context: c)).rows.count, 1)
        XCTAssertFalse(try page(d.tap(sessions.rows[0][0].key, c)).text.contains("other"))
    }

    @MainActor func testStatusModePreservesSelectionAndRejectsOldActions() async throws {
        let d = TelegramDesk()
        var c = TelegramDesk.Context()
        var s = CodexSession(id: "sample")
        s.projectPath = "/chosen"
        c.details = true; c.replies = true
        let t = DemoData.tasks().tasks[1]
        c.manage = true
        c.setProjects(["/chosen", t.folder], allStatuses: true, sessions: [s], tasks: [t])
        let card = try page(d.tap(d.alert(session: s, canReply: true).rows[0][0].key, c))
        d.sent(card, id: 8)
        guard case .result = d.tap(card.rows[1][0].key, c) else { return XCTFail() }
        let preview = try page(d.input("change", reply: 8, context: c))
        let taskCard = try page(d.tap(d.alert(task: t, canReply: false).rows[0][0].key, c))
        let stop = try page(d.tap(taskCard.rows[0][0].key, c))
        c.setProjects([], allStatuses: true, sessions: [s], tasks: [t])
        _ = try page(d.tap(stop.rows[0][0].key, c))
        _ = try page(d.tap(preview.rows[0][0].key, c))
        _ = try page(d.tap(card.rows[1][0].key, c))
        XCTAssertEqual(try page(d.input("/agents", reply: nil, context: c)).rows.count, 2)
        XCTAssertEqual(try page(d.input("/tasks", reply: nil, context: c)).rows.count, 2)
    }

    @MainActor func testVoiceFirstProjectAgentPreviewConfirmOnce() async throws {
        var c = TelegramDesk.Context()
        c.manage = true; c.folders = ["/private/project"]; c.agents = [.codex]; c.voice = true
        let d = TelegramDesk()
        let draft = try page(d.input("/cancel", reply: nil, dictated: true, context: c))
        XCTAssertTrue(draft.text.contains("/cancel"))
        let projects = try page(d.tap(draft.rows[1][0].key, c))
        let agents = try page(d.tap(projects.rows[0][0].key, c))
        guard case .prepare("/private/project", .codex, "/cancel") = d.tap(agents.rows[0][0].key, c) else { return XCTFail() }
        let plan = TelegramDesk.Plan(folder: c.folders[0], agent: .codex, goal: "/cancel", command: "npm test", branch: "main", commit: "a1b2c3d4")
        let confirmation = try page(d.prepared(plan, context: c))
        XCTAssertTrue(confirmation.text.contains("npm test"))
        XCTAssertFalse(confirmation.text.contains("/private"))
        let key = confirmation.rows[0][0].key
        guard case .start(let result) = d.tap(key, c) else { return XCTFail() }
        XCTAssertEqual(result.goal, "/cancel")
        _ = try page(d.tap(key, c))
        _ = try page(d.tap("../../../", c))
    }

    @MainActor func testSessionReplyReplacementCancellationExpiryAndPermission() async throws {
        var date = Date()
        let d = TelegramDesk(now: { date })
        var s = CodexSession(id: UUID().uuidString)
        s.projectPath = "/folder"
        s.title = "secret title"
        var c = TelegramDesk.Context()
        c.sessions = [s]; c.folders = ["/folder"]; c.replies = true
        let p = d.alert(session: s, canReply: true)
        XCTAssertFalse(p.text.contains("secret"))
        d.sent(p, id: 8)
        func preview(_ text: String) throws -> String {
            try page(d.input(text, reply: 8, context: c)).rows[0][0].key
        }
        let old = try preview("bad")
        let current = try preview("correct")
        _ = try page(d.tap(old, c))
        guard case .queue(let actual, "correct") = d.tap(current, c) else { return XCTFail() }
        XCTAssertEqual(actual.id, s.id)
        let expired = try preview("expire")
        date.addTimeInterval(121)
        _ = try page(d.tap(expired, c))
        let cancelled = try preview("cancel")
        _ = try page(d.input("/cancel", reply: nil, context: c))
        _ = try page(d.tap(cancelled, c))
        let denied = try preview("denied")
        c.replies = false
        _ = try page(d.tap(denied, c))
        _ = try page(d.input("unknown", reply: 123, context: c))
    }

    @MainActor func testTaskCardsRetryFeedbackSaveAndChangedSnapshot() async throws {
        let d = TelegramDesk()
        var c = TelegramDesk.Context()
        let t = DemoData.tasks().tasks[0]
        c.folders = [t.folder]; c.tasks = [t]; c.manage = true; c.agents = [t.agent]; c.branch = true
        let card = d.alert(task: t, canReply: true)
        d.sent(card, id: 1)
        let detail = try page(d.tap(card.rows[0][0].key, c))
        XCTAssertFalse(detail.text.contains(t.goal))
        let retry = try page(d.tap(detail.rows[0][1].key, c))
        guard case .resume(t.id, "") = d.tap(retry.rows[0][0].key, c) else { return XCTFail() }
        let note = try page(d.input("fix again", reply: 1, dictated: true, context: c))
        guard case .resume(t.id, "fix again") = d.tap(note.rows[0][0].key, c) else { return XCTFail() }
        let review = try page(d.tap(detail.rows[1][0].key, c))
        c.tasks[0].fingerprint = "changed"
        _ = try page(d.tap(review.rows[0][0].key, c))
        c.tasks[0] = t
        let save = try page(d.tap(detail.rows[1][0].key, c))
        guard case .save(t.id) = d.tap(save.rows[0][0].key, c) else { return XCTFail() }
        _ = try page(d.tap(save.rows[0][0].key, c))
    }

    @MainActor func testTaskStopAndRevocation() async throws {
        let d = TelegramDesk()
        var c = TelegramDesk.Context()
        let t = DemoData.tasks().tasks[1]
        c.tasks = [t]; c.manage = true
        let detail = try page(d.tap(d.alert(task: t, canReply: false).rows[0][0].key, c))
        let preview = try page(d.tap(detail.rows[0][0].key, c))
        guard case .stop(t.id) = d.tap(preview.rows[0][0].key, c) else { return XCTFail() }
        let again = try page(d.tap(detail.rows[0][0].key, c))
        c.manage = false
        _ = try page(d.tap(again.rows[0][0].key, c))
    }

    func testAssistantExtractionExcludesToolInputsAndReasoning() {
        let data = Data(#"{"type":"assistant","message":{"role":"assistant","content":[{"type":"thinking","text":"hidden"},{"type":"tool_use","text":"private"},{"type":"text","text":"answer"}]}}"#.utf8)
        XCTAssertEqual(CodexScanner.assistantText(data, agent: .claude), "answer")
        XCTAssertNil(CodexScanner.assistantText(data, agent: .codex))
        let user = Data(#"{"type":"response_item","payload":{"role":"user","type":"message","content":[{"type":"output_text","text":"private"}]}}"#.utf8)
        XCTAssertNil(CodexScanner.assistantText(user, agent: .codex))
    }
}

extension ScannerTests {
    func testExplicitAssistantReadBindsScannedFileAndProject() async throws {
        var data = try record("session_meta", ["id": "sample", "cwd": "/demo/project"])
        data.append(try record("event_msg", ["type": "task_complete", "last_agent_message": "done"]))
        data.append(try record("event_msg", ["type": "user_message", "message": "hidden"]))
        try data.write(to: journal)
        let scanner = CodexScanner()
        let snapshot = await scanner.scan(home: directory)
        var s = try XCTUnwrap(snapshot.sessions.first)
        let text = await scanner.latestAssistantText(for: s)
        XCTAssertEqual(text, "done")
        s.projectPath = "/other"
        let mismatch = await scanner.latestAssistantText(for: s)
        XCTAssertNil(mismatch)
        try data.write(to: journal, options: .atomic)
        let replaced = await scanner.latestAssistantText(for: snapshot.sessions[0])
        XCTAssertNil(replaced)
    }
}

/// No Telegram traffic. Fail on any unrecognised URL or unexpected method.
private final class FakeBotProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(url.host, "api.telegram.org")
        let data: Data
        if url.path.hasPrefix("/file/") {
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(url.lastPathComponent, "file_4.oga")
            data = Data("OggSExample".utf8)
        } else {
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            let body: String
            switch url.lastPathComponent {
            case "getMe": body = #"{"id":12345,"username":"example_bot","is_bot":true}"#
            case "getWebhookInfo": body = url.path.contains("conflict") ? #"{"url":"https://example.invalid"}"# : #"{"url":""}"#
            case "getUpdates": body = #"[{"update_id":99,"message":{"chat":{"type":"private","id":9},"from":{"id":9,"is_bot":false},"date":12345,"voice":{"duration":2,"file_id":"f"}}}]"#
            case "getFile": body = url.path.contains("unsafe") ? #"{"file_path":"voice/../private","file_size":11}"# : #"{"file_path":"voice/file_4.oga","file_size":11}"#
            case "sendMessage": body = #"{"message_id":345}"#
            case "editMessageText":
                let json: [String: Any]?
                if let stream = request.httpBodyStream {
                    stream.open()
                    defer { stream.close() }
                    json = try? JSONSerialization.jsonObject(with: stream) as? [String: Any]
                } else {
                    json = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                }
                XCTAssertEqual(json?["message_id"] as? Int, 345)
                XCTAssertEqual(json?["chat_id"] as? Int, 9)
                XCTAssertNotNil(json?["reply_markup"])
                XCTAssertNil(json?["protect_content"])
                body = #"{"message_id":345}"#
            case "answerCallbackQuery", "sendChatAction": body = "true"
            default: XCTFail("Unexpected bot call"); return
            }
            data = Data(("{\"ok\":true,\"result\":" + body + "}").utf8)
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

extension TelegramTests {
    private func bot(_ label: String) throws -> TelegramAPI {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeBotProtocol.self]
        return try TelegramAPI(token: "12345:abcdefghijklmnopqrstuv_" + label, configuration: config)
    }

    func testBotTransportWithoutNetwork() async throws {
        let client = try bot("test")
        defer { client.cancel() }
        let user = try await client.check()
        XCTAssertEqual(user.username, "example_bot")
        let batch = try await client.poll(offset: 99)
        XCTAssertEqual(batch.count, 1)
        guard case .voice(let voice, _) = batch[0].input(owner: 9, now: now) else { return XCTFail() }
        let audio = try await client.download(voice)
        XCTAssertEqual(audio, Data("OggSExample".utf8))
        let sent = try await client.send(TelegramPage("ok"), to: 9)
        XCTAssertEqual(sent, 345)
        await client.typing(in: 9)
        await client.answer("callback")
    }

    func testWebhookLeftAloneAndUnsafeFilePathRejected() async throws {
        let conflict = try bot("conflict"), unsafe = try bot("unsafe")
        defer { conflict.cancel(); unsafe.cancel() }
        do { _ = try await conflict.check(); XCTFail() } catch { XCTAssertEqual(error as? TelegramAPI.Failure, .conflict) }
        let voice = TelegramUpdate.Voice(file_id: "id", duration: 1, file_size: 11)
        do { _ = try await unsafe.download(voice); XCTFail() } catch { XCTAssertEqual(error as? TelegramAPI.Failure, .media) }
    }
}

extension TelegramTests {
    private func key(_ name: String, on page: TelegramPage) throws -> String {
        try XCTUnwrap(page.rows.flatMap { $0 }.first { $0.title == AppLanguage.current.string(name) }?.key)
    }

    @MainActor func testSwitchSearchVoiceAndResultsRespectScope() async throws {
        let d = TelegramDesk()
        var c = TelegramDesk.Context()
        c.manage = true; c.voice = true; c.details = true; c.agents = [.codex]
        var s = CodexSession(id: "first")
        s.projectPath = "/code/tank-sim"; s.phase = .completed
        var other = CodexSession(id: "other")
        other.projectPath = "/code/park"; other.phase = .interrupted
        c.setProjects(["/code/tank-sim"], allStatuses: true, sessions: [s, other], tasks: [])
        let list = try page(d.input("Найди проект Tank Sim.", reply: nil, dictated: true, context: c))
        XCTAssertEqual(list.rows.count, 3)
        let selected = try page(d.tap(list.rows[1][0].key, c))
        XCTAssertTrue(selected.text.contains("tank-sim"))
        let results = try page(d.input("Покажи результаты!", reply: nil, dictated: true, context: c))
        XCTAssertEqual(results.rows.count, 2)
        XCTAssertTrue(results.rows[0][0].title.contains("tank-sim"))
        let card = try page(d.tap(results.rows[0][0].key, c))
        guard case .result(let actual) = d.tap(try key("Last assistant text", on: card), c) else { return XCTFail() }
        XCTAssertEqual(actual.id, s.id)
        let draft = try page(d.input("Fix steering", reply: nil, dictated: true, context: c))
        let choices = try page(d.tap(try key("＋ New task", on: draft), c))
        guard case .prepare("/code/tank-sim", .codex, "Fix steering") = d.tap(choices.rows[0][0].key, c) else { return XCTFail() }
        let park = try page(d.input("/projects park", reply: nil, context: c))
        let limited = try page(d.tap(park.rows[1][0].key, c))
        XCTAssertFalse(limited.rows.flatMap { $0 }.contains { $0.title == AppLanguage.current.string("＋ New task") })
        let only = try page(d.input("/results", reply: nil, context: c))
        XCTAssertEqual(only.rows.count, 2)
        XCTAssertTrue(only.rows[0][0].title.contains("park"))
        _ = try page(d.input("/all", reply: nil, context: c))
        XCTAssertEqual(try page(d.input("/results", reply: nil, context: c)).rows.count, 3)
    }

    @MainActor func testWatchingOneProjectWhileAnotherIsSelected() async throws {
        let d = TelegramDesk()
        var c = TelegramDesk.Context()
        let paths: Set<String> = ["/code/park", "/code/tanks"]
        c.setProjects(paths, allStatuses: false, sessions: [], tasks: [])
        let park = try page(d.input("/projects park", reply: nil, context: c))
        _ = try page(d.tap(park.rows[1][0].key, c))
        d.sent(try page(d.input("/live", reply: nil, context: c)), id: 3)
        let tanks = try page(d.input("/projects tanks", reply: nil, context: c))
        _ = try page(d.tap(tanks.rows[1][0].key, c))
        let first = AgentTask(folder: "/code/tanks", goal: "hidden", agent: .codex, command: "")
        let second = AgentTask(folder: "/code/park", goal: "hidden", agent: .codex, command: "")
        c.setProjects(paths, allStatuses: false, sessions: [], tasks: [first])
        XCTAssertNil(d.nextEdit(c))
        c.setProjects(paths, allStatuses: false, sessions: [], tasks: [first, second])
        let update = try XCTUnwrap(d.nextEdit(c))
        XCTAssertEqual(update.id, 3)
        XCTAssertTrue(update.page.text.contains("park"))
        XCTAssertFalse(update.page.text.contains("tanks"))
        XCTAssertTrue(d.home(c).text.contains("tanks"))
        d.edited(update)
        c.setProjects(["/code/tanks"], allStatuses: false, sessions: [], tasks: [first, second])
        let revoked = try XCTUnwrap(d.nextEdit(c))
        XCTAssertTrue(revoked.finished)
        XCTAssertFalse(revoked.page.text.contains("park"))
    }

    @MainActor func testLiveEditsAreScopedDeduplicatedAndExpire() async throws {
        var clock = now
        let d = TelegramDesk(now: { clock })
        var c = TelegramDesk.Context()
        let folder = "/sample/code"
        var t = AgentTask(folder: folder, goal: "never in a live message", agent: .codex, command: "secret", now: clock)
        c.setProjects([folder], allStatuses: true, sessions: [], tasks: [t])
        let first = try page(d.input("/live", reply: nil, context: c))
        d.sent(first, id: 8)
        XCTAssertNil(d.nextEdit(c))
        let second = try page(d.input("/live", reply: nil, context: c))
        d.sent(second, id: 9)
        _ = try page(d.tap(try key("Stop updates", on: first), c))
        t.state = .running; t.started = clock
        t.steps = [.init(date: clock, phase: "testing", attempt: 2, key: "Running ", argument: "secret", detail: "")]
        c.setProjects([folder], allStatuses: true, sessions: [], tasks: [t])
        let change = try XCTUnwrap(d.nextEdit(c))
        XCTAssertEqual(change.id, 9)
        XCTAssertTrue(change.page.text.contains(AppLanguage.current.format("Attempt %lld", 2)))
        XCTAssertFalse(change.page.text.contains("secret"))
        XCTAssertFalse(change.page.text.contains(t.goal))
        d.edited(change)
        XCTAssertNil(d.nextEdit(c))
        clock.addTimeInterval(3301)
        let final = try XCTUnwrap(d.nextEdit(c))
        XCTAssertTrue(final.finished)
        d.edited(final)
        XCTAssertFalse(d.hasLiveCards)
    }

    @MainActor func testTaskProgressToReviewAndRevocation() async throws {
        let d = TelegramDesk()
        var c = TelegramDesk.Context()
        c.details = true; c.manage = true
        var t = AgentTask(folder: "/private/test", goal: "private goal", agent: .codex, command: "command")
        c.setProjects([t.folder], allStatuses: true, sessions: [], tasks: [t])
        d.sent(d.started(t, context: c), id: 345)
        t.state = .ready; t.summary = "private summary"; t.review = "private review"
        c.setProjects([t.folder], allStatuses: true, sessions: [], tasks: [t])
        let end = try XCTUnwrap(d.nextEdit(c))
        XCTAssertTrue(end.finished)
        XCTAssertFalse(end.page.text.contains("private"))
        let api = try bot("edit")
        defer { api.cancel() }
        try await api.edit(end, for: 9)
        d.edited(end)
        XCTAssertFalse(d.hasLiveCards)
        let card = try page(d.tap(try key("Open task", on: end.page), c))
        let content = try key("Result and review", on: card)
        let result = try page(d.tap(content, c))
        XCTAssertTrue(result.text.contains(t.summary))
        XCTAssertTrue(result.text.contains("private review"))
        c.setProjects([], allStatuses: true, sessions: [], tasks: [t])
        XCTAssertFalse(try page(d.tap(content, c)).text.contains("private"))
    }

    @MainActor func testTelegramJobUpdatesBeforeBoardAndLinksToCurrentReport() async throws {
        let d = TelegramDesk()
        var c = TelegramDesk.Context()
        c.details = true
        var t = AgentTask(folder: "/code/tank-sim", goal: "Fix terrain\nSecond line", agent: .codex, command: "secret")
        t.state = .running
        c.setProjects([t.folder], allStatuses: true, sessions: [], tasks: [t])
        let board = try page(d.input("/live", reply: nil, context: c))
        XCTAssertFalse(board.text.contains(t.title))
        d.sent(board, id: 1)
        let card = d.started(t, context: c, fromTelegramDraft: true)
        XCTAssertTrue(card.text.contains(t.title))
        XCTAssertFalse(card.text.contains("Second line"))
        XCTAssertEqual(card.text.components(separatedBy: AppLanguage.current.string("Running")).count, 2)
        d.sent(card, id: 2)
        t.state = .ready
        t.summary = "User requested report"
        c.setProjects([t.folder], allStatuses: true, sessions: [], tasks: [t])
        let edit = try XCTUnwrap(d.nextEdit(c))
        XCTAssertEqual(edit.id, 2)
        XCTAssertTrue(edit.finished)
        XCTAssertFalse(edit.page.text.contains(t.summary))
        XCTAssertEqual(d.nextEdit(c, excluding: [2])?.id, 1)
        XCTAssertNil(d.nextEdit(c, excluding: [1, 2]))
        d.edited(edit)
        let link = try key("Result and review", on: edit.page)
        let report = try page(d.tap(link, c))
        XCTAssertTrue(report.text.contains(t.summary))
        _ = try key("Open task", on: report)
        let alert = d.alert(task: t, canReply: false, canRead: true)
        let alertLink = try key("Result and review", on: alert)
        c.details = false
        XCTAssertFalse(try page(d.tap(alertLink, c)).text.contains(t.summary))
        c.details = true
        c.setProjects([], allStatuses: true, sessions: [], tasks: [t])
        XCTAssertFalse(try page(d.tap(link, c)).text.contains(t.summary))
        XCTAssertFalse(d.started(t, context: c, fromTelegramDraft: true).text.contains(t.title))
    }

    @MainActor func testEmptyProjectOffersNewTaskAndResultKeepsItsID() async throws {
        let d = TelegramDesk()
        var c = TelegramDesk.Context()
        c.details = true; c.manage = true; c.agents = [.codex]
        var t = AgentTask(folder: "/code/tank-sim", goal: String(repeating: "Terrain ", count: 40), agent: .codex, command: "")
        t.state = .ready; t.summary = "Regression fixed"
        c.setProjects([t.folder, "/code/park-sim"], allStatuses: false, sessions: [], tasks: [t])
        let park = try page(d.input("/projects park", reply: nil, context: c))
        _ = try page(d.tap(park.rows[1][0].key, c))
        let empty = try page(d.input("/tasks", reply: nil, context: c))
        XCTAssertTrue(empty.text.contains(AppLanguage.current.string("No tasks yet")))
        let choose = try page(d.tap(try key("＋ New task", on: empty), c))
        XCTAssertTrue(choose.text.contains("park-sim"))
        let projects = try page(d.tap(try key("Projects", on: empty), c))
        let tank = try XCTUnwrap(projects.rows.flatMap { $0 }.first { $0.title.contains("tank-sim") })
        _ = try page(d.tap(tank.key, c))
        let results = try page(d.input("/results", reply: nil, context: c))
        let first = results.rows[0][0]
        XCTAssertTrue(first.title.hasPrefix(String(t.id.uuidString.prefix(6))))
        XCTAssertTrue(first.title.contains(AppLanguage.current.string("Ready for you")))
        XCTAssertTrue(first.title.hasSuffix("…"))
        XCTAssertLessThanOrEqual(first.title.count, 60)
        XCTAssertTrue(try page(d.tap(first.key, c)).text.contains(t.summary))
        c.setProjects([], allStatuses: true, sessions: [], tasks: [t])
        XCTAssertFalse(try page(d.tap(first.key, c)).text.contains(t.summary))
        let limited = try page(d.input("/results", reply: nil, context: c))
        XCTAssertFalse(limited.rows[0][0].title.contains("Terrain"))
        XCTAssertTrue(limited.rows[0][0].title.contains(t.agent.rawValue))
    }

    @MainActor func testLiveSessionVoiceReplyIsAlwaysConfirmedAsText() async throws {
        let d = TelegramDesk()
        var c = TelegramDesk.Context()
        c.voice = true; c.replies = true
        var s = CodexSession(id: "live")
        s.projectPath = "/code"
        s.phase = .running; s.lastActivity = Date()
        c.setProjects(["/code"], allStatuses: true, sessions: [s], tasks: [])
        let receipt = d.queueReceipt("queued", session: s, context: c)
        let live = try page(d.tap(try key("Live progress", on: receipt), c))
        d.sent(live, id: 17)
        let preview = try page(d.input("Покажи прогресс", reply: 17, dictated: true, context: c))
        guard case .queue(let actual, "Покажи прогресс") = d.tap(try key("Confirm", on: preview), c) else { return XCTFail() }
        XCTAssertEqual(actual.identity, s.identity)
        _ = try page(d.tap(try key("Stop updates", on: live), c))
        XCTAssertFalse(d.hasLiveCards)
        XCTAssertEqual(c.sessions.first?.phase, .running)
    }
}
