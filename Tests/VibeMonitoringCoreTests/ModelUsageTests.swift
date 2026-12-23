import Foundation
import XCTest
@testable import VibeMonitoringCore

final class ModelUsageTests: XCTestCase {
    func record(_ model: String, _ amount: Int, _ total: Int) -> String {
        """
        {"type":"token_usage_record","payload":{"model":"\(model)","usage":{"total_tokens":\(amount)},"thread_token_usage":{"total_tokens":\(total)}}}
        """
    }

    func testCodexUsesResponseDeltaAndKeepsMissingModelSeparate() {
        let parser = JournalParser()
        var session = CodexSession(id: "sample")
        for line in [record("A", 10, 110), record("A", 10, 110), record("B", 25, 135), record("", 2, 137)] {
            parser.apply(Data(line.utf8), to: &session)
        }
        let smaller = #"{"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":130}}}}"#
        parser.apply(Data(smaller.utf8), to: &session)
        let summary = UsageSummary([session, session])
        XCTAssertEqual(summary.sessions, 1)
        XCTAssertEqual(summary.tokens, 137)
        XCTAssertEqual(summary.models.mapValues(\.tokens), ["A":10, "B":25, "Unattributed":102])
        XCTAssertNil(summary.estimatedUSD)
    }

    func testEarlierModelReadMergesOnceAndRemainsIncremental() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let dir = home.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("sample.jsonl")
        let lines = [#"{"type":"session_meta","payload":{"id":"example"}}"#, record("A", 10, 10),
                     String(repeating: " ", count: 1200), record("B", 15, 25)]
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: file)
        let scanner = CodexScanner(tailBytes: 1024)
        let first = await scanner.scan(home: home).sessions.first
        XCTAssertEqual(first?.modelBreakdown["Unattributed"]?.tokens, 10)
        try await scanner.loadEarlierModels(id: "example")
        try await scanner.loadEarlierModels(id: "example")
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((record("B", 20, 45) + "\n").utf8))
        try handle.close()
        let next = await scanner.scan(home: home).sessions.first
        XCTAssertEqual(next?.modelBreakdown.mapValues(\.tokens), ["A":10, "B":35])
    }

    func testClaudeSnapshotsReplacePriorTotalsAndSubsequentBlocksDeduplicate() {
        let format = ClaudeJournalFormat()
        var state = format.initialState(), s = CodexSession(id: "session", agent: .claude)
        let cost = #"{"type":"cost-state","sessionId":"session","totalCostUSD":2.5,"hasUnknownModelCost":false,"modelUsage":{"A":{"inputTokens":2,"cacheReadInputTokens":30,"cacheCreationInputTokens":4,"outputTokens":5,"thinkingTokens":3,"costUSD":2.5}}}"#
        let message = #"{"type":"assistant","message":{"id":"reply","model":"B","usage":{"output_tokens":10}}}"#
        for line in [cost, cost, message, message] { format.apply(Data(line.utf8), to: &s, state: &state) }
        XCTAssertEqual(s.usage?.total, 51)
        XCTAssertEqual(s.modelBreakdown.mapValues(\.tokens), ["A":41, "B":10])
        XCTAssertEqual(s.estimatedUSD, 2.5)
        XCTAssertEqual(s.modelBreakdown["A"]?.estimatedUSD, 2.5)
        XCTAssertNil(s.modelBreakdown["B"]?.estimatedUSD)
        s.claudeRoute = .team
        XCTAssertEqual(s.usageSource, "TeamClaude")
        format.apply(Data(cost.replacingOccurrences(of: "false", with: "true").utf8), to: &s, state: &state)
        XCTAssertNil(s.estimatedUSD)
        XCTAssertNil(s.modelBreakdown["A"]?.estimatedUSD)
    }

    func testClaudeRejectsWrongSessionAndInvalidCounters() {
        let format = ClaudeJournalFormat()
        var state = format.initialState(), s = CodexSession(id: "test", agent: .claude)
        for (id, value) in [("other", 2), ("test", -1), ("test", Int.max)] {
            let line = """
            {"type":"cost-state","sessionId":"\(id)","totalCostUSD":3,"modelUsage":{"X":{"inputTokens":\(value),"outputTokens":42}}}
            """
            format.apply(Data(line.utf8), to: &s, state: &state)
        }
        XCTAssertNil(s.usage)
    }
}
