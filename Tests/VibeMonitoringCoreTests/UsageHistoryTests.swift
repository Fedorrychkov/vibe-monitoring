import Foundation
import XCTest
@testable import VibeMonitoringCore

final class UsageHistoryTests: XCTestCase {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let now = ISO8601DateFormatter().date(from: "2026-12-23T12:00:00Z")!
    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 10800)!
        return calendar
    }

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
    }

    @discardableResult
    func write(_ name: String, _ lines: [String], terminated: Bool = true) throws -> URL {
        let path = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((lines.joined(separator: "\n") + (terminated ? "\n" : "")).utf8).write(to: path, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: path.path)
        return path
    }

    func record(_ id: String, _ stamp: String, model: String = "gpt-6.3-astra") -> String {
        """
        {"timestamp":"\(stamp)","type":"token_usage_record","payload":{"response_id":"\(id)","turn_id":"turn","model":"\(model)","usage":{"input_tokens":100,"cached_input_tokens":80,"output_tokens":20,"reasoning_output_tokens":10,"total_tokens":120},"thread_token_usage":{"total_tokens":999999}}}
        """
    }

    func read(_ scanner: UsageHistoryScanner = UsageHistoryScanner()) async throws -> UsageHistory {
        try await scanner.scan(codexHome: root, claudeHome: root, teamEnabled: true,
                               mapping: .init(team: ["team"], other: ["regular"]), now: now, calendar: calendar)
    }

    func testFractionalSecondsAndOffsetsAtLocalMidnight() async throws {
        try write("sessions/time.jsonl", [
            record("before", "2026-12-22T20:59:59.999Z"),
            record("midnight", "2026-12-23T00:00:00+03:00"),
            record("after", "2026-12-22T16:00:00.123456-05:00"),
            record("future", "2026-12-23T12:00:00.001Z"),
            record("invalid", "invalid")
        ])
        let report = try await read()
        XCTAssertEqual(report[.today].total.responses, 2)
        XCTAssertEqual(report[.week].total.responses, 3)
        XCTAssertEqual(report.skipped, 1)
    }

    func testProviderChangeRegroupsIndexedEventsWithoutChangingUsage() async throws {
        let scanner = UsageHistoryScanner()
        try write("projects/p/team.jsonl", [
            #"{"type":"assistant","timestamp":"2026-12-23T08:00:00Z","message":{"id":"m1","model":"claude-opus-5-6","usage":{"input_tokens":10,"output_tokens":20}}}"#
        ])
        let first = try await scanner.scan(codexHome: root, claudeHome: root, teamEnabled: true,
                                           mapping: nil, now: now, calendar: calendar)
        let second = try await read(scanner)
        for period in UsagePeriod.allCases {
            XCTAssertEqual(first[period].groups["Claude · provider unknown"]?.total.responses, 1)
            XCTAssertEqual(second[period].groups["TeamClaude"]?.total.responses, 1)
            XCTAssertNil(second[period].groups["Claude · provider unknown"])
            XCTAssertEqual(first[period].total.tokens.total, second[period].total.tokens.total)
            XCTAssertEqual(first[period].total.usd, second[period].total.usd)
        }
    }

    func testCalendarDaysAndDuplicateCodexRecords() async throws {
        let today = record("a", "2026-12-22T21:00:00Z")
        try write("sessions/long.jsonl", [record("old", "2026-11-23T20:59:59Z"), record("m", "2026-11-23T21:00:00Z"),
                                         record("w", "2026-12-16T21:00:00Z"), record("b", "2026-12-22T20:59:59Z"),
                                         today, today, record("future", "2026-12-23T14:00:00Z")])
        try write("sessions/copy.jsonl", [today])
        let report = try await read()
        XCTAssertEqual(report[.today].total.tokens.total, 120)
        XCTAssertEqual(report[.week].total.tokens.total, 360)
        XCTAssertEqual(report[.month].total.tokens.total, 480)
        XCTAssertEqual(report[.month].daily.count, 4)
        XCTAssertEqual(report[.today].total.usd ?? -1, 0.000992, accuracy: 1e-10)
    }

    func testIncrementalReadIgnoresIncompleteRecordsAndReplacesChangedFiles() async throws {
        let scanner = UsageHistoryScanner()
        let today = record("a", "2026-12-23T11:00:00.500Z")
        let path = try write("sessions/thread.jsonl", [today], terminated: false)
        let empty = try await read(scanner)
        XCTAssertEqual(empty[.today].total.responses, 0)
        let file = try FileHandle(forWritingTo: path)
        try file.seekToEnd()
        try file.write(contentsOf: Data("\n".utf8))
        try file.close()
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: path.path)
        let added = try await read(scanner)
        XCTAssertEqual(added[.today].total.responses, 1)
        try write("sessions/thread.jsonl", [record("b", "2026-12-23T11:00:00Z", model: "unknown")])
        let replaced = try await read(scanner)
        XCTAssertEqual(replaced[.today].total.unpriced, 120)
        XCTAssertNil(replaced[.today].total.usd)
    }

    func testClaudeCountsUniqueDatedMessagesAndResolvesOriginalProvider() async throws {
        let line = #"{"type":"assistant","timestamp":"2026-12-23T08:00:00Z","sessionId":"team","message":{"id":"m1","model":"claude-opus-5-6","usage":{"input_tokens":10,"output_tokens":20,"cache_read_input_tokens":100,"cache_creation_input_tokens":40,"cache_creation":{"ephemeral_1h_input_tokens":10}}}}"#
        let cost = #"{"type":"cost-state","totalCostUSD":500,"modelUsage":{}}"#
        try write("projects/p/regular.jsonl", [cost, line, line, line.replacingOccurrences(of: "team", with: "regular").replacingOccurrences(of: "m1", with: "m2")])
        try write("projects/p/other.jsonl", [line.replacingOccurrences(of: "team", with: "missing").replacingOccurrences(of: "m1", with: "m3")])
        try write("projects/p/other/subagents/nested.jsonl", [line.replacingOccurrences(of: "m1", with: "m4")])
        let report = try await read()
        let groups = report[.today].groups
        XCTAssertEqual(groups.count, 3)
        XCTAssertEqual(groups["TeamClaude"]?.total.tokens.total, 170)
        XCTAssertEqual(groups["TeamClaude"]?.total.usd ?? -1, 0.00069, accuracy: 1e-10)
        XCTAssertEqual(groups["Claude · other T3 provider"]?.total.responses, 1)
        XCTAssertEqual(groups["Claude · provider unknown"]?.total.responses, 1)
        XCTAssertEqual(report[.week].total.tokens.total, 510)
    }

    func testOnlyMatchingTurnCanFillMissingModelAndLegacyIsNotAdded() async throws {
        let context = #"{"type":"turn_context","payload":{"turn_id":"turn","model":"gpt-6.2-sol"}}"#
        let line = record("response", "2026-12-23T08:00:00Z").replacingOccurrences(of: #""model":"gpt-6.3-astra","#, with: "")
        let legacy = #"{"type":"event_msg","timestamp":"2026-12-23T08:00:00Z","payload":{"type":"token_count","info":{"last_token_usage":{"total_tokens":120},"total_token_usage":{"total_tokens":820}}}}"#
        try write("sessions/test.jsonl", [legacy, context, line, legacy, line.replacingOccurrences(of: "\"response\"", with: "\"next\"").replacingOccurrences(of: "\"turn\"", with: "\"other\"")])
        let report = try await read()
        XCTAssertEqual(report[.today].total.tokens.total, 240)
        XCTAssertEqual(report[.today].total.inferred, 120)
        XCTAssertEqual(report[.today].total.unpriced, 120)
    }

    func testOverFortyJournalsAndOversizedToolResult() async throws {
        for i in 1...41 { try write("sessions/\(i).jsonl", [record("\(i)", "2026-12-23T08:00:00Z")]) }
        try write("sessions/large.jsonl", [String(repeating: " ", count: 9 * 1024 * 1024), record("next", "2026-12-23T10:00:00Z")])
        let report = try await read()
        XCTAssertEqual(report.files, 42)
        XCTAssertEqual(report.skipped, 0)
        XCTAssertEqual(report[.today].total.responses, 42)
    }

    func testCostComponentsAndCacheDurations() throws {
        let usage = TokenUsage(input: 150, cachedInput: 100, cacheWriteInput: 40, output: 20, total: 170)
        let cost = try XCTUnwrap(TokenPrices.estimate(agent: .claude, model: "claude-opus-5-6", usage: usage, hourWrites: 10))
        XCTAssertEqual(cost.input, 0.00004, accuracy: 1e-10)
        XCTAssertEqual(cost.read, 0.00002, accuracy: 1e-10)
        XCTAssertEqual(cost.write, 0.00023, accuracy: 1e-10)
        XCTAssertEqual(cost.output, 0.0004, accuracy: 1e-10)
        XCTAssertEqual(cost.total, 0.00069, accuracy: 1e-10)
    }

    func testLongContextPricesApplyPerRequestAndUnknownRatesStayMissing() {
        let big = TokenUsage(input: 300000, cachedInput: 200000, output: 10000, total: 310000)
        XCTAssertEqual(TokenPrices.estimate(agent: .codex, model: "gpt-6.3-astra", usage: big)?.total ?? -1, 2.36, accuracy: 1e-9)
        XCTAssertEqual(TokenPrices.estimate(agent: .claude, model: "claude-haiku-5-5", usage: big)?.total ?? -1, 0.085, accuracy: 1e-9)
        XCTAssertNil(TokenPrices.estimate(agent: .codex, model: "unknown", usage: big))
        XCTAssertNil(TokenPrices.estimate(agent: .codex, model: "gpt-6.3-astra", usage: TokenUsage(total: 100)))
    }
}

extension UsageHistoryTests {
    func testProjectBreakdownReconcilesAcrossPeriodsProvidersAndWorktrees() async throws {
        let session = #"{"type":"session_meta","payload":{"cwd":"/demo/projects/orbit-api"}}"#
        let turn = #"{"type":"turn_context","payload":{"turn_id":"turn","cwd":"/demo/home/.codex/worktrees/invoices/orbit-api/src"}}"#
        let today = record("id1", "2026-12-23T09:00:00Z")
        let older = record("id2", "2026-12-19T10:00:00Z")
        let unpriced = record("id3", "2026-12-01T10:00:00Z", model: "new")
        try write("sessions/one.jsonl", [session, older, turn, today, today])
        try write("sessions/unknown.jsonl", [unpriced])
        let claude = #"{"type":"assistant","cwd":"/demo/projects/orbit-api/tools","timestamp":"2026-12-23T08:00:00Z","sessionId":"team","message":{"id":"m1","model":"claude-opus-5-6","usage":{"input_tokens":10,"output_tokens":20}}}"#
        try write("projects/p/team.jsonl", [claude, claude])
        let scanner = UsageHistoryScanner()
        let first = try await read(scanner)
        XCTAssertEqual(first.byProject(.today).count, 2)
        let report = try await scanner.scan(codexHome: root, claudeHome: root, teamEnabled: true,
            mapping: .init(team: ["team"], other: []), now: now, calendar: calendar, worktrees: DemoData.worktrees())
        let orbit = UsageProject(path: "/demo/projects/orbit-api")
        let project = try XCTUnwrap(report.byProject(.today)[orbit])
        XCTAssertEqual(project.total.tokens.total, 150)
        XCTAssertEqual(project.groups["TeamClaude"]?.models["claude-opus-5-6"]?.tokens.total, 30)
        XCTAssertEqual(project.groups["Codex"]?.total.responses, 1)
        XCTAssertEqual(report.byProject(.week)[orbit]?.daily.count, 2)
        XCTAssertEqual(report.byProject(.month)[.unknown]?.total.unpriced, 120)
        XCTAssertNil(report.byProject(.month)[.unknown]?.total.usd)
        for period in UsagePeriod.allCases {
            let groups = report.byProject(period).values
            XCTAssertEqual(groups.reduce(Int64(0)) { $0 + $1.total.tokens.total }, report[period].total.tokens.total)
            XCTAssertEqual(groups.reduce(0.0) { $0 + ($1.total.usd ?? 0) }, report[period].total.usd ?? -1, accuracy: 1e-10)
            XCTAssertEqual(groups.reduce(0) { $0 + $1.total.responses }, first[period].total.responses)
        }
    }

    func testNewTurnsAndMalformedPathsDoNotStealProjectUsage() async throws {
        let context = #"{"type":"turn_context","payload":{"turn_id":"turn","cwd":"/one/api"}}"#
        let next = context.replacingOccurrences(of: "/one", with: "/two")
        let first = record("a", "2026-12-23T09:00:00Z")
        let other = record("c", "2026-12-23T09:20:00Z").replacingOccurrences(of: #""turn""#, with: #""different""#)
        let path = try write("sessions/a.jsonl", [context, first])
        let scanner = UsageHistoryScanner()
        _ = try await read(scanner)
        let handle = try FileHandle(forWritingTo: path)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(([next, record("b", "2026-12-23T09:10:00Z"), other].joined(separator: "\n") + "\n").utf8))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: path.path)
        try write("projects/p/regular.jsonl", [
            #"{"type":"assistant","cwd":{},"timestamp":"2026-12-23T08:00:00Z","message":{"id":"m1","model":"new","usage":{"input_tokens":10,"output_tokens":20}}}"#
        ])
        let report = try await read(scanner)
        let projects = report.byProject(.today)
        XCTAssertEqual(projects.count, 3)
        XCTAssertEqual(projects[UsageProject(path: "/one/api")]?.total.responses, 1)
        XCTAssertEqual(projects[UsageProject(path: "/two/api")]?.total.responses, 1)
        XCTAssertEqual(projects[.unknown]?.total.responses, 2)
    }
}

extension UsageHistoryTests {
    func testRegroupingDeletedT3WorktreePreservesCachedUsage() async throws {
        let path = "/home/.t3/worktrees/group/t3-old"
        try write("sessions/one.jsonl", [
            #"{"type":"session_meta","payload":{"cwd":"/demo/projects/orbit-api"}}"#,
            record("a", "2026-12-23T09:00:00Z"),
            #"{"type":"turn_context","payload":{"turn_id":"turn","cwd":"\#(path)/Sources"}}"#,
            record("b", "2026-12-23T10:00:00Z")
        ])
        let scanner = UsageHistoryScanner()
        let first = try await read(scanner)
        XCTAssertEqual(first.byProject(.today).count, 2)
        var snapshot = DemoData.worktrees()
        snapshot.metadata.t3[path] = "/demo/projects/orbit-api"
        let report = try await scanner.scan(codexHome: root, claudeHome: root, teamEnabled: false,
            mapping: nil, now: now, calendar: calendar, worktrees: snapshot)
        let groups = report.byProject(.today)
        XCTAssertEqual(groups.count, 1)
        let total = try XCTUnwrap(groups[UsageProject(path: "/demo/projects/orbit-api")]?.total)
        XCTAssertEqual(total.responses, 2)
        XCTAssertEqual(total.tokens.total, first[.today].total.tokens.total)
        XCTAssertEqual(total.usd, first[.today].total.usd)
    }
}
